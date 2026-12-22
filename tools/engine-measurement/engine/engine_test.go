package engine

// The whole set on the Mac, once each, on the small space, checked with git.
// SPACE picks another space (big ones need a -timeout of an hour or more, for
// history), RUNS more repeats, REPOS keeps the generated
// repositories between tests, OUT keeps the results and what was written.

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"maps"
	"math/rand/v2"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	gogit "github.com/go-git/go-git/v5"
	"github.com/go-git/go-git/v5/plumbing"
	"github.com/go-git/go-git/v5/plumbing/object"
)

func command(t *testing.T, dir, name string, args ...string) string {
	t.Helper()
	cmd := exec.Command(name, args...)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("%s %v: %v\n%s", name, args, err, out)
	}
	return string(out)
}

func env(name, otherwise string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return otherwise
}

// serve starts the test server and gives its address.
func serve(t *testing.T, repos, out, space string) string {
	t.Helper()
	if _, err := os.Stat(filepath.Join(repos, space+".git", "measure.json")); err != nil {
		command(t, "..", "go", "run", "./generate", "-out", repos, "-space", space)
	}
	bin := filepath.Join(t.TempDir(), "server")
	command(t, "..", "go", "build", "-o", bin, "./server")
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	_, port, _ := net.SplitHostPort(l.Addr().String())
	l.Close()
	server := exec.Command(bin, "-repos", repos, "-results", out, "-port", port)
	if err := server.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { server.Process.Kill(); server.Wait() })
	url := "http://127.0.0.1:" + port
	for range 100 {
		if _, err := http.Get(url + "/manifest?space=" + space); err == nil {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}

	return url
}

func TestAll(t *testing.T) {
	space := env("SPACE", "small")
	repos := env("REPOS", t.TempDir())
	out := env("OUT", t.TempDir())
	runs, _ := strconv.Atoi(env("RUNS", "1"))
	url := serve(t, repos, out, space)

	config := Config{Server: url, Space: space, Dir: out, Runs: runs, Keep: true}
	var results []*Result
	for _, op := range Ops {
		config.Op = op
		result := Run(config)
		results = append(results, result)
		if result.Error != "" {
			t.Errorf("%s: %s", op, result.Error)
		}
		t.Logf("%-18s %9.3f s %8.1f MB  %s %v", op, result.MedianSeconds, result.MedianPeakMB, result.Note, result.Phases)
	}
	data, _ := json.MarshalIndent(results, "", " ")
	if err := os.WriteFile(filepath.Join(out, "mac-"+space+".json"), data, 0o644); err != nil {
		t.Fatal(err)
	}

	for _, op := range []string{"clone", "clone-depth1", "status", "commit", "commit-skipstatus", "commit-skipstatus-atomic", "commit-direct", "commit-direct-atomic", "pull-merge", "pull-merge-fast", "pull-merge-fast-atomic", "push", "push-direct", "push-several", "push-direct-several", "whole", "final"} {
		dir := (&run{Config: config}).dir(op)
		command(t, dir, "git", "fsck", "--full", "--strict")
		status := command(t, dir, "git", "status", "--porcelain")
		if (status == "") == (op == "status") {
			t.Errorf("%s: git status says %q", op, status)
		}
		if strings.HasPrefix(op, "push-") || op == "whole" {
			if branch := command(t, dir, "git", "status", "-sb"); strings.Contains(branch, "ahead") {
				t.Errorf("%s: after the push git says %q", op, branch)
			}
		}
		if strings.HasPrefix(op, "pull-") {
			want, _, _ := strings.Cut(command(t, dir, "git", "merge-tree", "--write-tree", "HEAD^1", "HEAD^2"), "\n")
			got := strings.TrimSpace(command(t, dir, "git", "rev-parse", "HEAD^{tree}"))
			if got != want {
				t.Errorf("%s: merged tree %s, git makes %s", op, got, want)
			}
		}
	}
	command(t, filepath.Join(repos, space+".git"), "git", "fsck", "--full")

	for _, mode := range []string{"commit", "pull"} {
		config.Op = mode
		done := make(chan error)
		go func() { done <- Stress(config) }()
		time.Sleep(3 * time.Second)
		Stop()
		if err := <-done; err != nil {
			t.Fatal(err)
		}
		report := Check(out)
		if !report.Opens || len(report.Problems)+len(report.Changes)+len(report.State.Errors) > 0 || Unfinished(out) {
			data, _ := json.Marshal(report)
			t.Errorf("after stress %s: %s", mode, data)
		}
	}
}

// TestKilled ends a process in the middle of commits and pulls, as iOS ends an
// app for its memory, and counts what was left, with go-git's writes and with
// atomic ones. KILLS=60 runs it.
func TestKilled(t *testing.T) {
	if mode := os.Getenv("STRESS"); mode != "" {
		Stress(Config{Server: os.Getenv("SERVER"), Space: env("SPACE", "small"), Dir: os.Getenv("OUT"), Op: mode,
			Atomic: os.Getenv("ATOMIC") == "true", Keep: true})
		return
	}
	kills, _ := strconv.Atoi(os.Getenv("KILLS"))
	if kills == 0 {
		t.Skip("set KILLS")
	}
	space := env("SPACE", "small")
	out := env("OUT", t.TempDir())
	url := serve(t, env("REPOS", t.TempDir()), out, space)
	// The kill comes at a random moment within this long after the operation began,
	// about as long as it takes; with atomic writes, which are slower, three times that.
	for _, c := range []struct {
		mode, begin string
		within      time.Duration
	}{{"commit", "committing", 20 * time.Millisecond}, {"pull", "fetching", 200 * time.Millisecond}} {
		for _, atomic := range []bool{false, true} {
			tally := map[string]int{}
			for range kills {
				os.Remove(statePath(out))
				child := exec.Command(os.Args[0], "-test.run=^TestKilled$")
				child.Env = append(os.Environ(), "STRESS="+c.mode, "SERVER="+url, "OUT="+out, "ATOMIC="+strconv.FormatBool(atomic))
				if err := child.Start(); err != nil {
					t.Fatal(err)
				}
				for deadline := time.Now().Add(time.Minute); time.Now().Before(deadline); time.Sleep(100 * time.Microsecond) {
					var s State
					data, err := os.ReadFile(statePath(out))
					if err == nil && json.Unmarshal(data, &s) == nil && s.Phase == c.begin && s.Iteration > 1 {
						break
					}
				}
				within := c.within
				if atomic {
					within *= 3
				}
				time.Sleep(rand.N(within))
				child.Process.Kill()
				child.Wait()
				found := outcome(Check(out))
				if atomic && strings.HasPrefix(found, "in the engine") && strings.Contains(found, "DAMAGED") {
					t.Errorf("atomic writes left damage: %s", found)
				}
				tally[found]++
			}
			for _, key := range slices.Sorted(maps.Keys(tally)) {
				t.Logf("%s atomic=%v: %2d x %s", c.mode, atomic, tally[key], key)
			}
		}
	}
}

// outcome puts a report in words. The test itself changes the page (editing),
// notes each step and makes the copy a pull starts from (preparing). The commit
// on that copy (committing first) is the engine's.
func outcome(r *Report) string {
	phase := r.State.Phase
	where := "in the engine (" + phase + ")"
	if phase == "editing" || phase == "committed" || phase == "preparing" || phase == "done" {
		where = "in the test's own steps (" + phase + ")"
	}
	what := []string{}
	if !r.Opens {
		what = append(what, "does not open")
	}
	for _, p := range r.Problems {
		what = append(what, "DAMAGED "+p)
	}
	words := map[string]string{
		"changed": "files written, not committed", "new": "files written, not committed",
		"staged": "index written, branch not moved", "staged deletion": "index written, branch not moved",
		"deleted": "files missing",
	}
	found := map[string]bool{}
	for _, c := range r.Changes {
		found[words[c]] = true
	}
	for _, l := range r.Leftovers {
		name := filepath.Base(l)
		for _, prefix := range []string{"tmp_index_", "tmp_ref_", "tmp_obj_", "tmp_pack_", "tmp_page_"} {
			if strings.HasPrefix(name, prefix) {
				name = prefix + "*"
			}
		}
		found["leaves "+name] = true
	}
	what = append(what, slices.Sorted(maps.Keys(found))...)
	if len(what) == 0 {
		what = []string{"clean"}
	}
	return where + ": " + strings.Join(what, "; ")
}

// TestCost times the operations named in OPS on this Mac, RUNS times each.
func TestCost(t *testing.T) {
	ops := strings.Fields(os.Getenv("OPS"))
	if len(ops) == 0 {
		t.Skip("set OPS")
	}
	space := env("SPACE", "small")
	out := env("OUT", t.TempDir())
	runs, _ := strconv.Atoi(env("RUNS", "20"))
	// Run empties the folder it is given, so it gets one of its own.
	config := Config{Server: serve(t, env("REPOS", t.TempDir()), out, space), Space: space, Dir: filepath.Join(out, "engine"), Runs: runs}
	for _, op := range ops {
		config.Op = op
		r := Run(config)
		if r.Error != "" {
			t.Fatal(r.Error)
		}
		s := slices.Sorted(slices.Values(r.Seconds))
		if c := r.Phases["check"]; len(c) > 0 {
			t.Logf("%s %s: of it the check for changes %.2f ms", space, op, median(c)*1000)
		}
		t.Logf("%s %s: median %.1f ms of %d, from %.1f to %.1f", space, op, r.MedianSeconds*1000, len(s), s[0]*1000, s[len(s)-1]*1000)
	}
}

// TestPhone runs the operations as the app does, without keeping copies, and
// reports the most the folder held. Copies made by clonefile are counted in full.
// DISK=1 runs it; give go test -count=1, or it spends long hashing what the last
// run read.
func TestPhone(t *testing.T) {
	if os.Getenv("DISK") == "" {
		t.Skip("set DISK")
	}
	space := env("SPACE", "small")
	out := env("OUT", t.TempDir())
	config := Config{Server: serve(t, env("REPOS", t.TempDir()), out, space), Space: space, Dir: filepath.Join(out, "engine"), Runs: 1}
	stop, peak := make(chan struct{}), make(chan int64)
	go func() {
		var most int64
		for {
			most = max(most, size(config.Dir))
			select {
			case <-stop:
				peak <- most
				return
			case <-time.After(50 * time.Millisecond):
			}
		}
	}()
	for _, op := range Ops {
		config.Op = op
		result := Run(config)
		if result.Error != "" {
			t.Errorf("%s: %s", op, result.Error)
		}
		t.Logf("%-20s %9.3f s %8.1f MB  %s, holds %d MB after", op, result.MedianSeconds, result.MedianPeakMB, result.Note, size(config.Dir)/1e6)
	}
	close(stop)
	t.Logf("%s: at most %d MB on disk, %d MB kept", space, <-peak/1e6, size(config.Dir)/1e6)
	left, _ := filepath.Glob(filepath.Join(config.Dir, "*", "*"))
	want := filepath.Join(config.Dir, "final", space)
	if len(left) != 1 || left[0] != want {
		t.Errorf("left %v, want only %s", left, want)
	}
	command(t, want, "git", "fsck", "--full", "--strict")
	if status := command(t, want, "git", "status", "--porcelain"); status != "" {
		t.Errorf("git status says %q", status)
	}
}

func size(dir string) (sum int64) {
	filepath.WalkDir(dir, func(_ string, d fs.DirEntry, err error) error {
		if err == nil && !d.IsDir() {
			if info, err := d.Info(); err == nil {
				sum += info.Size()
			}
		}
		return nil
	})
	return sum
}

// TestHistoryMerged compares history with git on a page changed in merged
// branches.
func TestHistoryMerged(t *testing.T) {
	dir := t.TempDir()
	clock := 1_700_000_000
	git := func(args ...string) {
		clock += 60
		t.Setenv("GIT_AUTHOR_DATE", fmt.Sprintf("%d +0000", clock))
		t.Setenv("GIT_COMMITTER_DATE", fmt.Sprintf("%d +0000", clock))
		command(t, dir, "git", append([]string{"-c", "user.name=Sample", "-c", "user.email=sample@example.com"}, args...)...)
	}
	change := func(file string, line int, text string) {
		lines := strings.Split("1 2 3 4 5 6 7 8 9 10", " ")
		if data, err := os.ReadFile(filepath.Join(dir, file)); err == nil {
			lines = strings.Split(strings.TrimSuffix(string(data), "\n"), "\n")
		}
		lines[line] = text
		if err := os.WriteFile(filepath.Join(dir, file), []byte(strings.Join(lines, "\n")+"\n"), 0o644); err != nil {
			t.Fatal(err)
		}
		git("add", "-A")
		git("commit", "-qm", file+" "+text)
	}
	side := func(name, file string, line int) {
		git("checkout", "-qb", name)
		change(file, line, name)
		git("checkout", "-q", "main")
	}
	git("init", "-q", "-b", "main")
	change("page.md", 0, "first")
	change("other.md", 0, "first")
	// Only the branch changed the page.
	side("one", "page.md", 1)
	change("other.md", 1, "main")
	git("merge", "-q", "--no-edit", "one")
	// Both changed it: the merge is a version of its own.
	side("two", "page.md", 2)
	change("page.md", 8, "main")
	git("merge", "-q", "--no-edit", "two")
	// The branch's change was thrown away by the merge: git leaves it out.
	side("three", "page.md", 3)
	change("other.md", 2, "again")
	git("merge", "-q", "--no-edit", "-s", "ours", "three")
	change("other.md", 3, "last")

	repo, _, err := openStore(dir, false, time.Time{})
	if err != nil {
		t.Fatal(err)
	}
	found, err := history(repo, "page.md")
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, h := range found {
		got = append(got, h.String())
	}
	want := strings.Fields(command(t, dir, "git", "rev-list", "HEAD", "--", "page.md"))
	first := strings.Fields(command(t, dir, "git", "rev-list", "--first-parent", "HEAD", "--", "page.md"))
	slices.Sort(got)
	slices.Sort(want)
	if !slices.Equal(got, want) {
		t.Errorf("history: %v, git: %v", got, want)
	}
	page := "page.md"
	log, err := repo.Log(&gogit.LogOptions{FileName: &page, Order: gogit.LogOrderCommitterTime})
	if err != nil {
		t.Fatal(err)
	}
	var theirs []string
	log.ForEach(func(c *object.Commit) error { theirs = append(theirs, c.Hash.String()); return nil })
	slices.Sort(theirs)
	t.Logf("versions: git %d, history %d, first parents only %d, go-git's Log %d (same as git: %v)",
		len(want), len(got), len(first), len(theirs), slices.Equal(theirs, want))
}

// TestShallow commits in a clone of depth 1, then pushes, or merges the
// server's new commits and pushes. Two things go-git cannot do there are
// expected: its merge base, and its push of a merge.
func TestShallow(t *testing.T) {
	space := env("SPACE", "small")
	repos, out := env("REPOS", t.TempDir()), t.TempDir()
	r, err := newRun(Config{Server: serve(t, repos, out, space), Space: space, Dir: out, Keep: true})
	if err != nil {
		t.Fatal(err)
	}
	pushes := []struct {
		name string
		push func(*gogit.Repository) error
	}{
		{"go-git push", func(repo *gogit.Repository) error { return repo.Push(&gogit.PushOptions{}) }},
		{"direct push", pushHead},
	}
	for _, merge := range []string{"", "go-git merge base", "own merge base"} {
		for _, p := range pushes {
			what := p.name
			if merge != "" {
				what = "pull with " + merge + ", " + p.name
			}
			t.Run(what, func(t *testing.T) {
				dir := t.TempDir()
				if err := r.server("reset"); err != nil {
					t.Fatal(err)
				}
				if _, err := gogit.PlainClone(dir, false, &gogit.CloneOptions{URL: r.url(), Depth: 1}); err != nil {
					t.Fatal(err)
				}
				repo, err := gogit.PlainOpen(dir)
				if err != nil {
					t.Fatal(err)
				}
				if err := edit(dir, r.page); err != nil {
					t.Fatal(err)
				}
				if err := commitPage(repo, dir, r.page); err != nil {
					t.Fatal(err)
				}
				if merge != "" {
					if err := r.server("advance"); err != nil {
						t.Fatal(err)
					}
					var done []string
					if merge == "go-git merge base" {
						err := pull(repo, dir, false, func(p string) { done = append(done, p) })
						if !errors.Is(err, plumbing.ErrObjectNotFound) || !slices.Equal(done, []string{"start", "fetch"}) {
							t.Fatalf("expected the merge base to fail, got %v after %v", err, done)
						}
						return
					}
					if err := pull(repo, dir, true, func(p string) { done = append(done, p) }); err != nil {
						t.Fatalf("pull: %v (parts done: %v)", err, done)
					}
					want, _, _ := strings.Cut(command(t, dir, "git", "merge-tree", "--write-tree", "HEAD^1", "HEAD^2"), "\n")
					if got := strings.TrimSpace(command(t, dir, "git", "rev-parse", "HEAD^{tree}")); got != want {
						t.Errorf("merged tree %s, git makes %s", got, want)
					}
				}
				err = p.push(repo)
				if merge != "" && p.name == "go-git push" {
					if err == nil || !strings.Contains(err.Error(), plumbing.ErrObjectNotFound.Error()) {
						t.Fatalf("expected the push to fail, got %v", err)
					}
					return
				}
				if err != nil {
					t.Fatalf("push: %v", err)
				}
				command(t, dir, "git", "fsck", "--full")
				server := filepath.Join(repos, space+".git")
				command(t, server, "git", "fsck", "--full")
				if got, want := command(t, server, "git", "rev-parse", "main"), command(t, dir, "git", "rev-parse", "HEAD"); got != want {
					t.Errorf("server is at %s, clone at %s", got, want)
				}
			})
		}
	}
}

// TestCases are what the made-up spaces do not hold: a deleted and an executable
// file, a folder that was a file, changes nobody committed, several commits on
// both sides of a push.
func TestCases(t *testing.T) {
	space := "small"
	repos, out := env("REPOS", t.TempDir()), t.TempDir()
	r, err := newRun(Config{Server: serve(t, repos, out, space), Space: space, Dir: out, Keep: true, Atomic: true, Op: "cases"})
	if err != nil {
		t.Fatal(err)
	}
	if err := r.server("reset"); err != nil {
		t.Fatal(err)
	}
	repo, err := cloned(r, "cases")
	if err != nil {
		t.Fatal(err)
	}
	dir := r.dir("cases")
	do := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	clean := func() {
		t.Helper()
		if s := command(t, dir, "git", "status", "--porcelain"); s != "" {
			t.Errorf("git status says %q", s)
		}
	}
	write := func(name, text string, mode os.FileMode) {
		full := filepath.Join(dir, name)
		do(os.MkdirAll(filepath.Dir(full), 0o755))
		do(os.WriteFile(full, []byte(text), mode))
		do(os.Chmod(full, mode))
	}
	sameHistory := func(name string) {
		t.Helper()
		got, err := history(repo, name)
		do(err)
		want := strings.Fields(command(t, dir, "git", "rev-list", "HEAD", "--", name))
		if len(got) != len(want) {
			t.Errorf("history of %s: %d versions, git %d", name, len(got), len(want))
		}
	}

	write("notes", "a file\n", 0o644)
	do(commitPage(repo, dir, "notes"))
	do(os.Remove(filepath.Join(dir, "notes")))
	do(commitPage(repo, dir, "notes"))
	clean()
	write("notes/run.sh", "one\n", 0o644)
	do(commitPage(repo, dir, "notes/run.sh"))
	command(t, dir, "git", "update-index", "--chmod=+x", "notes/run.sh")
	do(os.Chmod(filepath.Join(dir, "notes/run.sh"), 0o755))
	command(t, dir, "git", "-c", "user.name=Sample", "-c", "user.email=sample@example.com", "commit", "-qm", "mode")
	repo, err = r.open(dir)
	do(err)
	write("notes/run.sh", "two\n", 0o755)
	do(commitPage(repo, dir, "notes/run.sh"))
	clean()
	sameHistory("notes/run.sh")
	sameHistory("notes")

	// The server moves on; one of its pages has a change here that nobody committed.
	do(r.server("advance"))
	do(repo.Fetch(&gogit.FetchOptions{}))
	incoming := strings.Fields(command(t, dir, "git", "-c", "core.quotePath=false", "diff", "--name-only", "HEAD...origin/main"))
	incoming = slices.DeleteFunc(incoming, func(p string) bool { _, err := os.Stat(filepath.Join(dir, p)); return err != nil })
	do(edit(dir, incoming[0]))
	if err := pull(repo, dir, true, func(string) {}); err == nil || !strings.Contains(err.Error(), "not committed") {
		t.Errorf("pull over a change nobody committed: %v", err)
	}
	command(t, dir, "git", "checkout", "-q", "--", ".")
	repo, err = r.open(dir)
	do(err)
	do(pull(repo, dir, true, func(string) {}))
	clean()
	do(commitPage(repo, dir, r.page))
	do(pushHead(repo))
	do(edit(dir, r.page))
	do(commitPage(repo, dir, r.page))
	do(edit(dir, r.page))
	do(commitPage(repo, dir, r.page))
	do(pushHead(repo))
	clean()
	command(t, dir, "git", "fsck", "--full", "--strict")
	server := filepath.Join(repos, space+".git")
	command(t, server, "git", "fsck", "--full")
	if got, want := command(t, server, "git", "rev-parse", "main"), command(t, dir, "git", "rev-parse", "HEAD"); got != want {
		t.Errorf("server is at %s, clone at %s", got, want)
	}
}

func cloned(r *run, name string) (*gogit.Repository, error) {
	if _, err := gogit.PlainClone(r.dir(name), false, &gogit.CloneOptions{URL: r.url()}); err != nil {
		return nil, err
	}
	return r.open(r.dir(name))
}

// TestLosesNothing holds the states in which a push or a merge could lose what
// somebody wrote, and others that a pull has to get right.
func TestLosesNothing(t *testing.T) {
	space := "small"
	repos, out := env("REPOS", t.TempDir()), t.TempDir()
	r, err := newRun(Config{Server: serve(t, repos, out, space), Space: space, Dir: out, Keep: true, Atomic: true})
	if err != nil {
		t.Fatal(err)
	}
	server := filepath.Join(repos, space+".git")
	git := func(t *testing.T, dir string, args ...string) string {
		t.Helper()
		return strings.TrimSpace(command(t, dir, "git", append([]string{"-c", "user.name=Sample", "-c", "user.email=sample@example.com"}, args...)...))
	}
	// Each case has a clone, and somebody else's clone to push from.
	setup := func(t *testing.T) (repo *gogit.Repository, dir, other string) {
		t.Helper()
		if err := r.server("reset"); err != nil {
			t.Fatal(err)
		}
		name := strings.ReplaceAll(t.Name(), "/", "-")
		repo, err := cloned(r, name)
		if err != nil {
			t.Fatal(err)
		}
		other = filepath.Join(t.TempDir(), "other")
		git(t, ".", "clone", "-q", r.url(), other)
		return repo, r.dir(name), other
	}
	theyPush := func(t *testing.T, other string) string {
		t.Helper()
		git(t, other, "add", "-A")
		git(t, other, "commit", "-qm", "Theirs")
		git(t, other, "push", "-q")
		return git(t, other, "rev-parse", "HEAD")
	}
	do := func(t *testing.T, err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	nothing := func(string) {}

	t.Run("push after a conflict", func(t *testing.T) {
		repo, dir, other := setup(t)
		do(t, edit(other, r.page))
		theirs := theyPush(t, other)
		do(t, edit(dir, r.page))
		do(t, commitPage(repo, dir, r.page))
		if err := pull(repo, dir, true, nothing); err == nil || !strings.Contains(err.Error(), "conflict") {
			t.Fatalf("pull: %v, want a conflict", err)
		}
		if err := pushHead(repo); err == nil {
			t.Error("the push was not refused")
		}
		if now := git(t, server, "rev-parse", "main"); now != theirs {
			t.Error("their commit is gone from the server")
		}
	})
	t.Run("staged text", func(t *testing.T) {
		repo, dir, other := setup(t)
		do(t, edit(other, r.page))
		theyPush(t, other)
		do(t, edit(dir, r.page))
		tree, err := repo.Worktree()
		do(t, err)
		do(t, tree.AddWithOptions(&gogit.AddOptions{Path: r.page, SkipStatus: true}))
		before, err := os.ReadFile(filepath.Join(dir, r.page))
		do(t, err)
		if err := pull(repo, dir, true, nothing); err == nil {
			t.Error("the pull did not stop")
		}
		if after, _ := os.ReadFile(filepath.Join(dir, r.page)); string(after) != string(before) {
			t.Error("the text that was staged is gone")
		}
	})
	t.Run("staged deletion", func(t *testing.T) {
		repo, dir, other := setup(t)
		do(t, edit(other, r.page))
		theyPush(t, other)
		git(t, dir, "rm", "-q", "--", r.page)
		if err := pull(repo, dir, true, nothing); err == nil {
			t.Error("the pull did not stop")
		}
	})
	t.Run("pull again after a fetch", func(t *testing.T) {
		repo, dir, other := setup(t)
		do(t, edit(other, r.page))
		theirs := theyPush(t, other)
		do(t, repo.Fetch(&gogit.FetchOptions{}))
		do(t, pull(repo, dir, true, nothing))
		git(t, dir, "merge-base", "--is-ancestor", theirs, "HEAD")
		head := git(t, dir, "rev-parse", "HEAD")
		do(t, pull(repo, dir, true, nothing))
		if now := git(t, dir, "rev-parse", "HEAD"); now != head {
			t.Error("a pull with nothing new made a commit")
		}
		do(t, pushHead(repo))
		do(t, pushHead(repo)) // with nothing to send
	})
	t.Run("executable file", func(t *testing.T) {
		repo, dir, other := setup(t)
		do(t, os.WriteFile(filepath.Join(other, "run.sh"), []byte("one\n"), 0o755))
		theyPush(t, other)
		do(t, pull(repo, dir, true, nothing))
		if s := git(t, dir, "status", "--porcelain"); s != "" {
			t.Errorf("git status says %q", s)
		}
	})
	t.Run("symbolic link", func(t *testing.T) {
		repo, dir, other := setup(t)
		do(t, os.Symlink(r.page, filepath.Join(dir, "link")))
		if err := commitPage(repo, dir, "link"); err == nil {
			t.Error("the commit took a link for a file")
		}
		do(t, os.Remove(filepath.Join(dir, "link")))
		do(t, os.Symlink(r.page, filepath.Join(other, "link")))
		theyPush(t, other)
		if err := pull(repo, dir, true, nothing); err == nil {
			t.Error("the merge took a link for a file")
		}
	})
}

// TestLarge shows how the memory of a clone and of an added file grows with the
// size and the number of files. LARGE=1 runs it; it writes up to 2.5 GB.
func TestLarge(t *testing.T) {
	if os.Getenv("LARGE") == "" {
		t.Skip("set LARGE")
	}
	noise := rand.NewChaCha8([32]byte{1})
	for _, c := range []struct{ files, size int }{{100, 2e6}, {200, 2e6}, {400, 2e6}, {1, 50e6}, {1, 150e6}} {
		t.Run(fmt.Sprintf("%d of %d MB", c.files, c.size/1e6), func(t *testing.T) {
			from := t.TempDir()
			command(t, from, "git", "init", "-q", "-b", "main")
			data := make([]byte, c.size)
			for i := range c.files {
				noise.Read(data)
				if err := os.WriteFile(filepath.Join(from, fmt.Sprintf("%d.bin", i)), data, 0o644); err != nil {
					t.Fatal(err)
				}
			}
			data = nil
			command(t, from, "git", "add", ".")
			command(t, from, "git", "-c", "user.name=Sample", "-c", "user.email=sample@example.com", "commit", "-qm", "files")
			for range 2 {
				_, peak, base, err := measure(func() error {
					_, err := gogit.PlainClone(filepath.Join(t.TempDir(), "clone"), false, &gogit.CloneOptions{URL: "file://" + from})
					return err
				})
				t.Logf("clone: %.0f MB, before %.0f MB, error %v", peak, base, err)
			}
			if c.files > 1 {
				return
			}
			repo, err := gogit.PlainInit(filepath.Join(from, "new"), false)
			if err != nil {
				t.Fatal(err)
			}
			if err := os.Rename(filepath.Join(from, "0.bin"), filepath.Join(from, "new", "0.bin")); err != nil {
				t.Fatal(err)
			}
			_, peak, base, err := measure(func() error {
				tree, err := repo.Worktree()
				if err != nil {
					return err
				}
				return tree.AddWithOptions(&gogit.AddOptions{Path: "0.bin", SkipStatus: true})
			})
			t.Logf("add: %.0f MB, before %.0f MB, error %v", peak, base, err)
		})
	}
}
