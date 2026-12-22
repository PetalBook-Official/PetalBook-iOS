package engine

// What happens when iOS pauses or ends the app in the middle of a commit or a
// pull: Stress repeats the operation and notes each step in a file; Check looks
// at the repository it was working on.

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"time"

	git "github.com/go-git/go-git/v5"
	"github.com/go-git/go-git/v5/plumbing"
	"github.com/go-git/go-git/v5/plumbing/object"
)

type State struct {
	Mode      string    `json:"mode"`
	Space     string    `json:"space"`
	Iteration int       `json:"iteration"`
	Phase     string    `json:"phase"`
	At        time.Time `json:"at"`
	Running   bool      `json:"running"`
	Errors    []string  `json:"errors,omitempty"`
}

var stopped atomic.Bool

// Stop ends Stress after the operation in progress.
func Stop() { stopped.Store(true) }

func statePath(dir string) string { return filepath.Join(dir, "suspend.json") }

func writeState(dir string, s *State) error {
	s.At = time.Now()
	data, err := json.Marshal(s)
	if err != nil {
		return err
	}
	tmp := statePath(dir) + ".tmp"
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, statePath(dir))
}

// Stress repeats commits or pulls (Op "commit" or "pull") until Stop.
func Stress(c Config) error {
	stopped.Store(false)
	r, err := newRun(c)
	if err != nil {
		return err
	}
	if err := r.base(); err != nil {
		return err
	}
	state := &State{Mode: c.Op, Space: c.Space, Running: true}
	note := func(phase string) {
		state.Phase = phase
		if err := writeState(c.Dir, state); err != nil {
			state.Errors = append(state.Errors, err.Error())
		}
		progress.Store(fmt.Sprintf("%s %d: %s", c.Op, state.Iteration, phase))
	}
	var repo *git.Repository
	for !stopped.Load() {
		state.Iteration++
		switch c.Op {
		case "commit":
			// One repository for all commits, so it grows like a used one.
			if repo == nil {
				note("preparing")
				if repo, err = r.fresh("suspend"); err != nil {
					return err
				}
			}
			note("editing")
			if err = edit(r.dir("suspend"), r.page); err == nil {
				note("committing")
				err = r.commitWorktree(repo, true)
			}
			note("committed")
		case "pull":
			note("preparing")
			if repo, err = r.preparePull("suspend", note); err == nil {
				note("fetching")
				err = pull(repo, r.dir("suspend"), true, func(done string) {
					switch done {
					case "fetch":
						note("merging")
					case "merge":
						note("writing files")
					case "checkout":
						note("done")
					}
				})
			}
		default:
			return fmt.Errorf("unknown mode %q", c.Op)
		}
		if err != nil {
			// A connection that died while the app was paused shows up here.
			state.Errors = append(state.Errors, fmt.Sprintf("iteration %d, %s: %v", state.Iteration, state.Phase, err))
			note("failed")
			if len(state.Errors) >= 5 {
				break
			}
		}
	}
	state.Running = false
	note(state.Phase)
	if !c.Keep {
		if err := os.RemoveAll(filepath.Join(c.Dir, c.Space)); err != nil {
			return err
		}
	}
	progress.Store("")
	return nil
}

// Report says what state the repository of the last Stress is in.
type Report struct {
	State      *State            `json:"state"`
	Opens      bool              `json:"opens"`
	Head       string            `json:"head"`
	Commits    int               `json:"commits"`
	Changes    map[string]string `json:"changes"`
	Leftovers  []string          `json:"leftovers"`
	Problems   []string          `json:"problems"`
	RepoFolder string            `json:"repoFolder"`
}

// Unfinished tells whether a Stress was ended without a Stop.
func Unfinished(dir string) bool {
	var s State
	data, err := os.ReadFile(statePath(dir))
	return err == nil && json.Unmarshal(data, &s) == nil && s.Running
}

func Check(dir string) *Report {
	report := &Report{State: &State{}}
	problem := func(what string, err error) {
		if err != nil {
			report.Problems = append(report.Problems, what+": "+err.Error())
		}
	}
	data, err := os.ReadFile(statePath(dir))
	if err == nil {
		err = json.Unmarshal(data, report.State)
	}
	if err != nil {
		problem("state file", err)
		return report
	}
	// The report keeps how the test was found; the next start must not look again.
	if report.State.Running {
		ended := *report.State
		ended.Running = false
		data, _ := json.Marshal(ended)
		problem("state file", os.WriteFile(statePath(dir), data, 0o644))
	}
	report.RepoFolder = "final/" + report.State.Space + "-suspend-" + report.State.Mode
	root := filepath.Join(dir, filepath.FromSlash(report.RepoFolder))
	problem("looking for leftovers", filepath.WalkDir(filepath.Join(root, ".git"), func(p string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if n := d.Name(); !d.IsDir() && (strings.HasSuffix(n, ".lock") || strings.HasPrefix(n, "tmp_")) {
			rel, _ := filepath.Rel(root, p)
			report.Leftovers = append(report.Leftovers, rel)
		}
		return nil
	}))
	repo, err := git.PlainOpen(root)
	if err != nil {
		problem("open", err)
		return report
	}
	head, err := headCommit(repo)
	if err != nil {
		problem("HEAD", err)
		return report
	}
	report.Opens = true
	report.Head = head.Hash.String()
	seen := map[plumbing.Hash]bool{head.Hash: true}
	for todo := []*object.Commit{head}; len(todo) > 0; {
		c := todo[len(todo)-1]
		todo = todo[:len(todo)-1]
		report.Commits++
		for _, h := range c.ParentHashes {
			if seen[h] {
				continue
			}
			seen[h] = true
			p, err := repo.CommitObject(h)
			if err != nil {
				problem("commit "+h.String(), err)
				continue
			}
			todo = append(todo, p)
		}
	}
	committed := map[string]plumbing.Hash{}
	problem("trees of HEAD", files(repo.Storer, head.TreeHash, "", committed))
	for p, h := range committed {
		if err := repo.Storer.HasEncodedObject(h); err != nil {
			problem("file "+p, err)
		}
	}
	report.Changes, err = scan(repo, root)
	problem("index and files", err)
	// A pull writes whole pages of the server; other text in one is half a page.
	// The test edits a page itself while preparing.
	if report.State.Mode == "pull" && report.State.Phase != "preparing" && report.State.Phase != "committing first" {
		for p, what := range report.Changes {
			data, err := os.ReadFile(filepath.Join(root, p))
			if what == "changed" && (err != nil || repo.Storer.HasEncodedObject(plumbing.ComputeHash(plumbing.BlobObject, data)) != nil) {
				report.Problems = append(report.Problems, "half a page")
			}
		}
	}
	return report
}
