package engine

import (
	"bytes"
	"fmt"
	"io"
	"math/rand/v2"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/go-git/go-billy/v5/osfs"
	gogit "github.com/go-git/go-git/v5"
	"github.com/go-git/go-git/v5/plumbing"
	"github.com/go-git/go-git/v5/plumbing/format/index"
	"github.com/go-git/go-git/v5/plumbing/protocol/packp"
)

func sample(t *testing.T, dir string, args ...string) string {
	t.Helper()
	return strings.TrimSpace(command(t, dir, "git", append([]string{"-c", "user.name=Sample", "-c", "user.email=sample@example.com"}, args...)...))
}

func write(t *testing.T, dir, name, text string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, name), []byte(text), 0o644); err != nil {
		t.Fatal(err)
	}
}

func read(t *testing.T, dir, name string) string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(dir, name))
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

func opened(t *testing.T, dir string) *gogit.Repository {
	t.Helper()
	repo, _, err := openStore(dir, true, time.Time{})
	if err != nil {
		t.Fatal(err)
	}
	return repo
}

// pair is a server with one commit of two pages, and a clone of it.
func pair(t *testing.T) (server, dir string) {
	t.Helper()
	server, dir = filepath.Join(t.TempDir(), "server"), filepath.Join(t.TempDir(), "clone")
	sample(t, ".", "init", "-q", "-b", "main", server)
	write(t, server, "page.md", "first\n")
	write(t, server, "other.md", "first\n")
	sample(t, server, "add", "-A")
	sample(t, server, "commit", "-qm", "first")
	sample(t, ".", "clone", "-q", "file://"+server, dir)
	return server, dir
}

// TestMergeBase compares the own merge base with git's, in histories with clocks
// that are wrong and histories that crossed.
func TestMergeBase(t *testing.T) {
	type node struct {
		time    int
		parents []int
	}
	graphs := map[string][]node{
		// 1 is the best common commit, made with a slow clock; 0 is seen first.
		"slow clock": {{100, nil}, {50, []int{0}}, {150, []int{0}}, {151, []int{0}}, {170, []int{1, 2}}, {180, []int{1, 3}}},
		"crossed":    {{100, nil}, {110, []int{0}}, {120, []int{0}}, {130, []int{1, 2}}, {140, []int{2, 1}}},
		"apart":      {{100, nil}, {110, nil}},
		"no change":  {{100, nil}, {110, []int{0}}, {120, []int{1}}},
	}
	random := rand.New(rand.NewPCG(1, 2))
	for i := range 60 {
		var g []node
		for n := range 14 {
			c := node{time: 100 + random.IntN(40)}
			for range min(n, 1+random.IntN(2)) {
				if p := max(0, n-1-random.IntN(4)); !slices.Contains(c.parents, p) {
					c.parents = append(c.parents, p)
				}
			}
			g = append(g, c)
		}
		graphs[fmt.Sprintf("random %d", i)] = g
	}
	dir := t.TempDir()
	sample(t, dir, "init", "-q", "-b", "main")
	var script strings.Builder
	mark, first := 0, map[string]int{}
	for name, g := range graphs {
		first[name] = mark + 1
		for i, c := range g {
			mark++
			fmt.Fprintf(&script, "reset refs/heads/v%d\n\ncommit refs/heads/v%d\nmark :%d\ncommitter S <s@example.com> %d +0000\ndata <<X\n%s %d\nX\n", mark, mark, mark, 1_700_000_000+c.time, name, i)
			for j, p := range c.parents {
				fmt.Fprintf(&script, "%s :%d\n", []string{"from", "merge"}[min(j, 1)], first[name]+p)
			}
			script.WriteString("\n")
		}
	}
	write(t, dir, "script", script.String())
	command(t, dir, "sh", "-c", "git fast-import --quiet < script")
	repo := opened(t, dir)
	several := 0
	for name, g := range graphs {
		a, b := first[name]+len(g)-2, first[name]+len(g)-1
		out := command(t, dir, "sh", "-c", fmt.Sprintf("git merge-base --all v%d v%d || true", a, b))
		want := strings.Fields(out)
		commit := func(n int) plumbing.Hash {
			ref, err := repo.Reference(plumbing.NewBranchReferenceName(fmt.Sprintf("v%d", n)), true)
			if err != nil {
				t.Fatal(err)
			}
			return ref.Hash()
		}
		x, err := repo.CommitObject(commit(a))
		if err != nil {
			t.Fatal(err)
		}
		y, err := repo.CommitObject(commit(b))
		if err != nil {
			t.Fatal(err)
		}
		got, err := mergeBase(repo, x, y)
		if len(want) != 1 {
			several++
			if err == nil {
				t.Errorf("%s: took %s, git finds %d", name, got.Hash, len(want))
			}
			continue
		}
		if err != nil || got.Hash.String() != want[0] {
			t.Errorf("%s: not the one git finds, %s (error %v)", name, want[0], err)
		}
	}
	t.Logf("%d histories, %d without exactly one merge base", len(graphs), several)
}

// They took a change back; it was made on a device with a slow clock. With an
// older commit as the base, the merge would bring the change here back.
func TestSlowClockUndoesNothing(t *testing.T) {
	server, dir := pair(t)
	at := func(seconds int, d string, args ...string) {
		t.Helper()
		when := fmt.Sprintf("%d +0000", time.Now().Unix()+int64(seconds))
		t.Setenv("GIT_COMMITTER_DATE", when)
		sample(t, d, args...)
	}
	sample(t, server, "checkout", "-qb", "slow")
	write(t, server, "page.md", "changed\n")
	at(-5000, server, "commit", "-qam", "slow clock")
	sample(t, dir, "fetch", "-q")
	for i, d := range []string{server, dir} {
		sample(t, d, "checkout", "-q", "main")
		write(t, d, fmt.Sprintf("own%d.md", i), "new\n")
		sample(t, d, "add", "-A")
		at(100+i, d, "commit", "-qm", "own")
		at(200+i, d, "merge", "-q", "--no-edit", []string{"slow", "origin/slow"}[i])
	}
	write(t, server, "page.md", "first\n")
	at(300, server, "commit", "-qam", "taken back")
	if err := pull(opened(t, dir), dir, true, func(string) {}); err != nil {
		t.Fatal(err)
	}
	if got := read(t, dir, "page.md"); got != "first\n" {
		t.Errorf("the page says %q, they had taken that back", got)
	}
}

// meddler changes a file at one moment of an operation.
type meddler struct {
	*wrapped
	onBlob  func()
	onIndex func()
}

func (m *meddler) SetEncodedObject(o plumbing.EncodedObject) (plumbing.Hash, error) {
	if m.onBlob != nil && o.Type() == plumbing.BlobObject {
		m.onBlob()
	}
	return m.wrapped.SetEncodedObject(o)
}

func (m *meddler) Index() (*index.Index, error) {
	if m.onIndex != nil {
		m.onIndex()
	}
	return m.wrapped.Index()
}

func meddled(t *testing.T, dir string) (*gogit.Repository, *meddler) {
	t.Helper()
	_, s, err := openStore(dir, true, time.Time{})
	if err != nil {
		t.Fatal(err)
	}
	m := &meddler{wrapped: s}
	repo, err := gogit.Open(m, osfs.New(dir))
	if err != nil {
		t.Fatal(err)
	}
	return repo, m
}

// Text saved while a commit or a pull runs must be in it or be seen afterwards.
func TestSavedMeanwhile(t *testing.T) {
	commits := map[string]func(*gogit.Repository, string) error{
		"own commit": func(repo *gogit.Repository, dir string) error { return commitPage(repo, dir, "page.md") },
		"go-git": func(repo *gogit.Repository, dir string) error {
			return (&run{Config: Config{Dir: filepath.Dir(dir)}, page: "page.md", result: &Result{}}).commitWorktree(repo, false)
		},
		"go-git with SkipStatus": func(repo *gogit.Repository, dir string) error {
			return (&run{Config: Config{Dir: filepath.Dir(dir)}, page: "page.md", result: &Result{}}).commitWorktree(repo, true)
		},
	}
	for name, commit := range commits {
		for _, times := range []int{1, 1000} {
			t.Run(fmt.Sprintf("%s, saved %d times", name, times), func(t *testing.T) {
				server, dir := pair(t)
				repo, m := meddled(t, dir)
				write(t, dir, "page.md", "saved 0\n")
				n := 0
				m.onBlob = func() {
					if n < times {
						n++
						write(t, dir, "page.md", fmt.Sprintf("saved %d\n", n))
					}
				}
				err := commit(repo, dir)
				m.onBlob = nil
				last := read(t, dir, "page.md")
				if name != "own commit" && times > 1 && err == nil {
					t.Error("go-git staged a page that never stood still")
				}
				if times == 1 && err != nil {
					t.Fatal(err)
				}
				if err == nil && sample(t, dir, "show", "HEAD:page.md") == strings.TrimSpace(last) {
					return
				}
				// Not in the commit, so a pull that changes the page has to stop.
				sample(t, server, "pull", "-q", dir, "main")
				write(t, server, "page.md", "theirs\n")
				sample(t, server, "commit", "-qam", "theirs")
				if err := pull(opened(t, dir), dir, true, func(string) {}); err == nil {
					t.Error("the pull did not stop")
				}
				if read(t, dir, "page.md") != last {
					t.Error("the saved text is gone")
				}
			})
		}
	}
	t.Run("pull", func(t *testing.T) {
		server, dir := pair(t)
		write(t, server, "page.md", "theirs\n")
		sample(t, server, "commit", "-qam", "theirs")
		repo, m := meddled(t, dir)
		m.onIndex = func() {
			if read(t, dir, "page.md") == "theirs\n" { // written, but not in the index yet
				write(t, dir, "page.md", "mine!!\n")
			}
		}
		if err := pull(repo, dir, true, func(string) {}); err != nil {
			t.Fatal(err)
		}
		m.onIndex = nil
		if read(t, dir, "page.md") != "mine!!\n" {
			t.Fatal("the test changed nothing")
		}
		write(t, server, "page.md", "theirs again\n")
		sample(t, server, "commit", "-qam", "again")
		if err := pull(opened(t, dir), dir, true, func(string) {}); err == nil {
			t.Error("the pull did not stop")
		}
		if read(t, dir, "page.md") != "mine!!\n" {
			t.Error("the saved text is gone")
		}
	})
}

// A push has worked only when the server says so for the branch.
func TestPushAnswer(t *testing.T) {
	server, dir := pair(t)
	refs := func() []byte {
		out := command(t, server, "git", "receive-pack", "--advertise-refs", ".")
		return append([]byte("001f# service=git-receive-pack\n0000"), out...)
	}()
	var answer []byte
	fake := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) {
		if q.Method == http.MethodGet {
			w.Header().Set("Content-Type", "application/x-git-receive-pack-advertisement")
			w.Write(refs)
			return
		}
		io.Copy(io.Discard, q.Body)
		w.Header().Set("Content-Type", "application/x-git-receive-pack-result")
		w.Write(answer)
	}))
	defer fake.Close()
	sample(t, dir, "remote", "set-url", "origin", fake.URL)
	write(t, dir, "page.md", "mine\n")
	sample(t, dir, "commit", "-qam", "mine")
	before := sample(t, dir, "rev-parse", "origin/main")

	report := func(unpack string, statuses ...*packp.CommandStatus) []byte {
		var b bytes.Buffer
		r := packp.ReportStatus{UnpackStatus: unpack, CommandStatuses: statuses}
		if err := r.Encode(&b); err != nil {
			t.Fatal(err)
		}
		return b.Bytes()
	}
	line := func(ref, status string) *packp.CommandStatus {
		return &packp.CommandStatus{ReferenceName: plumbing.ReferenceName(ref), Status: status}
	}
	for _, c := range []struct {
		name   string
		answer []byte
		works  bool
		gogit  bool // what go-git's own push makes of it
	}{
		{"nothing", nil, false, true},
		{"no word on the branch", report("ok"), false, true},
		{"another branch", report("ok", line("refs/heads/other", "ok")), false, true},
		{"unpack failed", report("failed", line("refs/heads/main", "ok")), false, false},
		{"refused", report("ok", line("refs/heads/main", "hook declined")), false, false},
		{"ok", report("ok", line("refs/heads/main", "ok")), true, true},
	} {
		answer = c.answer
		for name, p := range map[string]struct {
			push func(*gogit.Repository) error
			want bool
		}{
			"own":    {pushHead, c.works},
			"go-git": {func(r *gogit.Repository) error { return r.Push(&gogit.PushOptions{}) }, c.gogit},
		} {
			sample(t, dir, "update-ref", "refs/remotes/origin/main", before)
			err := p.push(opened(t, dir))
			moved := sample(t, dir, "rev-parse", "origin/main") != before
			if (err == nil) != p.want || moved != p.want {
				t.Errorf("%s, %s push: error %v, counted as sent %v, want %v", c.name, name, err, moved, p.want)
			}
		}
	}
}
