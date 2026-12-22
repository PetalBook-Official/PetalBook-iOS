// Package engine times the Git work of an engine on the phone, done with go-git.
package engine

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"sync/atomic"
	"time"

	git "github.com/go-git/go-git/v5"
	"github.com/go-git/go-git/v5/plumbing/object"
)

// Config says what to measure. Server is the address of ./server, Dir a folder
// the engine may fill, Runs how often each operation is repeated. Atomic writes
// the index and branches in one step (storer.go). Limit is the longest one run
// of history may take, in seconds; 0 is 60 for the big spaces and 300 otherwise.
// Keep leaves every copy an operation made, which only the tests want.
type Config struct {
	Server string `json:"server"`
	Space  string `json:"space"`
	Dir    string `json:"dir"`
	Runs   int    `json:"runs"`
	Op     string `json:"op"`

	Atomic bool    `json:"atomic"`
	Limit  float64 `json:"limit"`
	Keep   bool    `json:"keep"`
}

// Ops lists the operations in the order they are best run in.
var Ops = []string{
	"clone-depth1", "clone", "open",
	"status", "status-scan",
	"commit", "commit-skipstatus", "commit-skipstatus-atomic", "commit-direct", "commit-direct-atomic",
	"history", "history-walk",
	"pull-merge", "pull-merge-fast", "pull-merge-fast-atomic",
	"push", "push-direct", "push-several", "push-direct-several",
	"whole", "final",
}

type Result struct {
	Op            string               `json:"op"`
	Atomic        bool                 `json:"atomic,omitempty"`
	Seconds       []float64            `json:"seconds"`
	PeakMB        []float64            `json:"peakMB"`
	BaseMB        []float64            `json:"baseMB"`
	MedianSeconds float64              `json:"medianSeconds"`
	MedianPeakMB  float64              `json:"medianPeakMB"`
	Phases        map[string][]float64 `json:"phases,omitempty"`
	Note          string               `json:"note,omitempty"`
	Error         string               `json:"error,omitempty"`
}

var progress atomic.Value

// Progress says what is being done now.
func Progress() string {
	s, _ := progress.Load().(string)
	return s
}

type run struct {
	Config
	page   string
	result *Result
	store  *wrapped // set by an operation that has a time limit
}

// phase adds the time since start to the named part of the run.
func (r *run) phase(name string, start *time.Time) {
	if r.result.Phases == nil {
		r.result.Phases = map[string][]float64{}
	}
	r.result.Phases[name] = append(r.result.Phases[name], time.Since(*start).Seconds())
	*start = time.Now()
}

func (r *run) dir(name string) string {
	// The repositories that stay for fsck are together in one folder.
	switch name {
	case "final":
		return filepath.Join(r.Dir, "final", r.Space)
	case "suspend":
		return filepath.Join(r.Dir, "final", r.Space+"-suspend-"+r.Op)
	}
	return filepath.Join(r.Dir, r.Space, name)
}
func (r *run) url() string { return r.Server + "/git/" + r.Space + ".git" }

// server asks the test server to reset or advance the space.
func (r *run) server(action string) error {
	res, err := http.Post(r.Server+"/"+action+"?space="+r.Space, "", nil)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(res.Body)
		return fmt.Errorf("%s: %s %s", action, res.Status, body)
	}
	return nil
}

func newRun(c Config) (*run, error) {
	r := &run{Config: c, result: &Result{Op: c.Op}}
	res, err := http.Get(c.Server + "/manifest?space=" + c.Space)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	var m struct {
		Page  string
		Pages int
	}
	if err := json.NewDecoder(res.Body).Decode(&m); err != nil {
		return nil, fmt.Errorf("manifest of %s: %s: %w", c.Space, res.Status, err)
	}
	r.page = m.Page
	if r.Limit == 0 {
		r.Limit = 300
		if m.Pages >= 10000 {
			r.Limit = 60
		}
	}
	if !c.Keep {
		// What an ended app left of other spaces goes.
		entries, _ := os.ReadDir(c.Dir)
		for _, e := range entries {
			if e.IsDir() && e.Name() != "final" && e.Name() != c.Space {
				if err := os.RemoveAll(filepath.Join(c.Dir, e.Name())); err != nil {
					return nil, err
				}
			}
		}
	}
	for _, d := range []string{c.Space, "final"} {
		if err := os.MkdirAll(filepath.Join(c.Dir, d), 0o755); err != nil {
			return nil, err
		}
	}
	return r, nil
}

// base makes the full clone the other operations start from, if it is not there.
func (r *run) base() error {
	if _, err := git.PlainOpen(r.dir("base")); err == nil {
		return nil
	}
	progress.Store(r.Op + ": first clone")
	if err := r.server("reset"); err != nil {
		return err
	}
	tmp := r.dir("base.tmp")
	if err := os.RemoveAll(tmp); err != nil {
		return err
	}
	if _, err := git.PlainClone(tmp, false, &git.CloneOptions{URL: r.url()}); err != nil {
		return err
	}
	return os.Rename(tmp, r.dir("base"))
}

// fresh gives a new copy of the base clone, opened anew so nothing is cached.
func (r *run) fresh(name string) (*git.Repository, error) {
	if err := copyTree(r.dir("base"), r.dir(name)); err != nil {
		return nil, err
	}
	return r.open(r.dir(name))
}

// Run does one operation Runs times. Errors are part of the result.
func Run(c Config) *Result {
	c.Runs = max(c.Runs, 1)
	r, err := newRun(c)
	if err != nil {
		return &Result{Op: c.Op, Error: err.Error()}
	}
	op, ok := operations[c.Op]
	if !ok {
		return &Result{Op: c.Op, Error: "unknown operation"}
	}
	if c.Op == "final" {
		r.Runs = 1
	}
	for i := range r.Runs {
		err := r.once(i, op)
		if r.store != nil && r.store.stopped {
			r.result.Note = fmt.Sprintf("stopped after %g s", r.Limit)
			break
		}
		if err != nil {
			r.result.Error = fmt.Sprintf("run %d: %v", i+1, err)
			break
		}
	}
	r.result.Atomic = r.Atomic
	r.result.MedianSeconds = median(r.result.Seconds)
	r.result.MedianPeakMB = median(r.result.PeakMB)
	progress.Store("")
	return r.result
}

func (r *run) once(i int, op operation) error {
	if r.Op != "clone" && r.Op != "clone-depth1" {
		if err := r.base(); err != nil {
			return err
		}
	}
	progress.Store(fmt.Sprintf("%s: preparing %d of %d", r.Op, i+1, r.Runs))
	timed, err := op(r)
	if err != nil {
		return err
	}
	progress.Store(fmt.Sprintf("%s: run %d of %d", r.Op, i+1, r.Runs))
	seconds, peak, base, err := measure(timed)
	if r.store != nil && r.store.stopped {
		r.result.PeakMB = append(r.result.PeakMB, peak)
		r.result.BaseMB = append(r.result.BaseMB, base)
		return errStopped
	}
	if err != nil {
		return err
	}
	r.result.Seconds = append(r.result.Seconds, seconds)
	r.result.PeakMB = append(r.result.PeakMB, peak)
	r.result.BaseMB = append(r.result.BaseMB, base)
	if r.Keep {
		return nil
	}
	return r.tidy(i == r.Runs-1)
}

// tidy removes what the next run or operation does not need: each run's copy.
// The last first clone becomes the base of what follows, and after "final" only
// the repository to check is left.
func (r *run) tidy(last bool) error {
	switch {
	case r.Op == "final":
		return os.RemoveAll(filepath.Join(r.Dir, r.Space))
	case r.Op == "whole" && last:
		kept := filepath.Join(r.Dir, "final", r.Space+"-whole")
		if err := os.RemoveAll(kept); err != nil {
			return err
		}
		return os.Rename(r.dir("whole"), kept)
	case r.Op == "clone" && last:
		return os.Rename(r.dir("clone"), r.dir("base"))
	}
	return os.RemoveAll(r.dir(r.Op))
}

func median(v []float64) float64 {
	if len(v) == 0 {
		return 0
	}
	s := slices.Sorted(slices.Values(v))
	return (s[(len(s)-1)/2] + s[len(s)/2]) / 2
}

func signature() *object.Signature {
	return &object.Signature{Name: "Sample", Email: "sample@example.com", When: time.Now()}
}
