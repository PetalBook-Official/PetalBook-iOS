package engine

import (
	"container/heap"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"time"

	git "github.com/go-git/go-git/v5"
	"github.com/go-git/go-git/v5/plumbing"
	"github.com/go-git/go-git/v5/plumbing/object"
)

// operation prepares one run, untimed, and returns the part that is timed.
type operation func(r *run) (func() error, error)

var operations = map[string]operation{
	"clone":        cloneOp("clone", 0),
	"clone-depth1": cloneOp("clone-depth1", 1),

	// Opening: the repository, HEAD and the list of files.
	"open": func(r *run) (func() error, error) {
		return func() error {
			repo, err := r.open(r.dir("base"))
			if err != nil {
				return err
			}
			head, err := repo.Head()
			if err != nil {
				return err
			}
			if _, err := repo.CommitObject(head.Hash()); err != nil {
				return err
			}
			idx, err := repo.Storer.Index()
			if err != nil {
				return err
			}
			r.result.Note = fmt.Sprintf("%d files", len(idx.Entries))
			return nil
		}, nil
	},

	// State of all files after one change: go-git's own way.
	"status": changed("status", func(r *run, repo *git.Repository) error {
		tree, err := repo.Worktree()
		if err != nil {
			return err
		}
		status, err := tree.Status()
		if err != nil {
			return err
		}
		if len(status) != 1 {
			return fmt.Errorf("%d changed files, want 1", len(status))
		}
		return nil
	}),
	// The same answer from comparing the index with HEAD and with file times and sizes.
	"status-scan": changed("status-scan", func(r *run, repo *git.Repository) error {
		status, err := scan(repo, r.dir("status-scan"))
		if err != nil {
			return err
		}
		if len(status) != 1 {
			return fmt.Errorf("%d changed files, want 1: %v", len(status), status)
		}
		return nil
	}),

	// git add + git commit, as go-git offers them.
	"commit": changed("commit", func(r *run, repo *git.Repository) error {
		return r.commitWorktree(repo, false)
	}),
	// The same without the status of all files that Add takes by default.
	"commit-skipstatus": changed("commit-skipstatus", func(r *run, repo *git.Repository) error {
		return r.commitWorktree(repo, true)
	}),
	"commit-skipstatus-atomic": func(r *run) (func() error, error) {
		r.Atomic = true
		return changed("commit-skipstatus-atomic", func(r *run, repo *git.Repository) error {
			return r.commitWorktree(repo, true)
		})(r)
	},
	// Only the objects on the path of the page are written.
	"commit-direct": changed("commit-direct", func(r *run, repo *git.Repository) error {
		return commitPage(repo, r.dir("commit-direct"), r.page)
	}),
	// The same with the index and the branch written in one step.
	"commit-direct-atomic": func(r *run) (func() error, error) {
		r.Atomic = true
		return changed("commit-direct-atomic", func(r *run, repo *git.Repository) error {
			return commitPage(repo, r.dir("commit-direct-atomic"), r.page)
		})(r)
	},

	"final": finalOp,

	// git log -- <page>, as go-git offers it, stopped at the time limit.
	"history": func(r *run) (func() error, error) {
		repo, store, err := openStore(r.dir("base"), false, time.Now().Add(time.Duration(r.Limit*float64(time.Second))))
		if err != nil {
			return nil, err
		}
		r.store = store
		return func() error {
			log, err := repo.Log(&git.LogOptions{FileName: &r.page, Order: git.LogOrderCommitterTime})
			if err != nil {
				return err
			}
			n := 0
			err = log.ForEach(func(*object.Commit) error { n++; return nil })
			r.result.Note = fmt.Sprintf("%d versions", n)
			if err == io.EOF {
				err = nil
			}
			return err
		}, nil
	},
	// The same answer, looking up only the trees on the path, each once.
	"history-walk": func(r *run) (func() error, error) {
		repo, err := r.open(r.dir("base"))
		if err != nil {
			return nil, err
		}
		return func() error {
			commits, err := history(repo, r.page)
			r.result.Note = fmt.Sprintf("%d versions", len(commits))
			return err
		}, nil
	},

	"pull-merge":             pullOp("pull-merge", false, false),
	"pull-merge-fast":        pullOp("pull-merge-fast", true, false),
	"pull-merge-fast-atomic": pullOp("pull-merge-fast-atomic", true, true),

	// git push of one commit, as go-git offers it.
	"push": pushOp("push", 1, func(repo *git.Repository) error {
		return repo.Push(&git.PushOptions{})
	}),
	// The same, sending exactly the new objects instead of searching the history for them.
	"push-direct": pushOp("push-direct", 1, pushHead),
	// What a day without a connection leaves: 20 commits.
	"push-several": pushOp("push-several", 20, func(repo *git.Repository) error {
		return repo.Push(&git.PushOptions{})
	}),
	"push-direct-several": pushOp("push-direct-several", 20, pushHead),

	// What a phone would do, one after the other on one copy, with atomic writes:
	// a commit with SkipStatus, a fetch and merge, a push; then 20 commits and a push.
	"whole": func(r *run) (func() error, error) {
		r.Atomic = true
		dir := r.dir("whole")
		if err := r.server("reset"); err != nil {
			return nil, err
		}
		repo, err := r.fresh("whole")
		if err != nil {
			return nil, err
		}
		return func() error {
			commit := func() error {
				if err := edit(dir, r.page); err != nil {
					return err
				}
				return r.commitPart(repo)
			}
			if err := commit(); err != nil {
				return err
			}
			if err := r.server("advance"); err != nil {
				return err
			}
			start := time.Now()
			if err := pull(repo, dir, true, func(string) {}); err != nil {
				return err
			}
			r.phase("pull", &start)
			if err := pushHead(repo); err != nil {
				return err
			}
			r.phase("push", &start)
			for range 20 {
				if err := commit(); err != nil {
					return err
				}
			}
			start = time.Now()
			if err := pushHead(repo); err != nil {
				return err
			}
			r.phase("push of 20", &start)
			return nil
		}, nil
	},
}

func cloneOp(name string, depth int) operation {
	return func(r *run) (func() error, error) {
		old := []string{name}
		if !r.Keep {
			old = append(old, "base", "final")
		}
		for _, o := range old {
			if err := os.RemoveAll(r.dir(o)); err != nil {
				return nil, err
			}
		}
		if err := r.server("reset"); err != nil {
			return nil, err
		}
		return func() error {
			_, err := git.PlainClone(r.dir(name), false, &git.CloneOptions{URL: r.url(), Depth: depth})
			return err
		}, nil
	}
}

// edit changes the page the way a person would: a line at its end.
func edit(dir, page string) error {
	f, err := os.OpenFile(filepath.Join(dir, page), os.O_APPEND|os.O_WRONLY, 0)
	if err != nil {
		return err
	}
	_, err = fmt.Fprintf(f, "Changed on the phone at %s.\n", time.Now().Format(time.RFC3339Nano))
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	return err
}

// finalOp makes the repository that stays for git fsck. On one copy it writes in
// each way the operations do: go-git's commit, the direct commit, a fetch and
// merge, a push.
func finalOp(r *run) (func() error, error) {
	if err := r.server("reset"); err != nil {
		return nil, err
	}
	repo, err := r.fresh("final")
	if err != nil {
		return nil, err
	}
	dir := r.dir("final")
	return func() error {
		if err := edit(dir, r.page); err != nil {
			return err
		}
		if err := r.commitWorktree(repo, true); err != nil {
			return err
		}
		if err := edit(dir, r.page); err != nil {
			return err
		}
		if err := commitPage(repo, dir, r.page); err != nil {
			return err
		}
		if err := r.server("advance"); err != nil {
			return err
		}
		if err := pull(repo, dir, true, func(string) {}); err != nil {
			return err
		}
		return repo.Push(&git.PushOptions{})
	}, nil
}

// changed runs f on a copy of the base clone in which one page was changed.
func changed(name string, f func(*run, *git.Repository) error) operation {
	return func(r *run) (func() error, error) {
		repo, err := r.fresh(name)
		if err != nil {
			return nil, err
		}
		if err := edit(r.dir(name), r.page); err != nil {
			return nil, err
		}
		return func() error { return f(r, repo) }, nil
	}
}

// commitPart is a commit with SkipStatus that is timed as one part.
func (r *run) commitPart(repo *git.Repository) error {
	tree, err := repo.Worktree()
	if err != nil {
		return err
	}
	start := time.Now()
	if err := tree.AddWithOptions(&git.AddOptions{Path: r.page, SkipStatus: true}); err != nil {
		return err
	}
	_, err = tree.Commit("Change a page", &git.CommitOptions{Author: signature()})
	r.phase("commit", &start)
	return err
}

func (r *run) commitWorktree(repo *git.Repository, skipStatus bool) error {
	tree, err := repo.Worktree()
	if err != nil {
		return err
	}
	start := time.Now()
	if err := tree.AddWithOptions(&git.AddOptions{Path: r.page, SkipStatus: skipStatus}); err != nil {
		return err
	}
	r.phase("add", &start)
	_, err = tree.Commit("Change a page", &git.CommitOptions{Author: signature()})
	r.phase("commit", &start)
	return err
}

// history lists the commits that changed the page, newest first, as
// git log -- <page> does: at a merge that took the page unchanged from a parent
// only that parent is followed, otherwise all of them. It ends at a rename.
func history(repo *git.Repository, page string) ([]plumbing.Hash, error) {
	head, err := headCommit(repo)
	if err != nil {
		return nil, err
	}
	seen := map[lookup]version{}
	queuedAlready := map[plumbing.Hash]bool{head.Hash: true}
	q := &queue{{Commit: head}}
	var changed []plumbing.Hash
	for q.Len() > 0 {
		commit := heap.Pop(q).(queued).Commit
		current, err := entryAt(repo.Storer, commit.TreeHash, page, seen)
		if err != nil {
			return nil, err
		}
		var follow []*object.Commit
		same := false
		for i := range commit.NumParents() {
			parent, err := commit.Parent(i)
			if errors.Is(err, object.ErrParentNotFound) || errors.Is(err, plumbing.ErrObjectNotFound) {
				continue // the end of a shallow clone
			}
			if err != nil {
				return nil, err
			}
			previous, err := entryAt(repo.Storer, parent.TreeHash, page, seen)
			if err != nil {
				return nil, err
			}
			if previous == current {
				follow, same = []*object.Commit{parent}, true
				break
			}
			follow = append(follow, parent)
		}
		if !same && (len(follow) > 0 || current != version{}) {
			changed = append(changed, commit.Hash)
		}
		for _, parent := range follow {
			if !queuedAlready[parent.Hash] {
				queuedAlready[parent.Hash] = true
				heap.Push(q, queued{Commit: parent})
			}
		}
	}
	return changed, nil
}

func pushOp(name string, commits int, push func(*git.Repository) error) operation {
	return func(r *run) (func() error, error) {
		if err := r.server("reset"); err != nil {
			return nil, err
		}
		repo, err := r.fresh(name)
		if err != nil {
			return nil, err
		}
		for range commits {
			if err := edit(r.dir(name), r.page); err != nil {
				return nil, err
			}
			if err := commitPage(repo, r.dir(name), r.page); err != nil {
				return nil, err
			}
		}
		if repo, err = r.open(r.dir(name)); err != nil {
			return nil, err
		}
		return func() error { return push(repo) }, nil
	}
}
