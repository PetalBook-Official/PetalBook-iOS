// go-git merges by fast-forward only, so this is a three-way merge of trees by
// path. It does the case without conflicts: a file changed on both sides in
// different ways stops it, and so is never merged line by line. So does a file to
// be written that has changes nobody committed, staged or not, and a symbolic
// link. Renames are not followed and a file that became a folder is not handled.
package engine

import (
	"container/heap"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"time"

	git "github.com/go-git/go-git/v5"
	"github.com/go-git/go-git/v5/plumbing"
	"github.com/go-git/go-git/v5/plumbing/filemode"
	"github.com/go-git/go-git/v5/plumbing/format/index"
	"github.com/go-git/go-git/v5/plumbing/object"
)

// pull fetches and merges the branch of the server into the current one.
// phase is told when each part is done.
func pull(repo *git.Repository, dir string, fastBase bool, phase func(string)) error {
	phase("start")
	if err := repo.Fetch(&git.FetchOptions{}); err != nil && !errors.Is(err, git.NoErrAlreadyUpToDate) {
		return err
	}
	phase("fetch")
	ours, err := headCommit(repo)
	if err != nil {
		return err
	}
	ref, err := repo.Reference("refs/remotes/origin/main", true)
	if err != nil {
		return err
	}
	theirs, err := repo.CommitObject(ref.Hash())
	if err != nil {
		return err
	}
	var base *object.Commit
	if fastBase {
		base, err = mergeBase(repo, ours, theirs)
	} else {
		var bases []*object.Commit
		if bases, err = ours.MergeBase(theirs); err == nil && len(bases) != 1 {
			err = fmt.Errorf("%d merge bases", len(bases))
		} else if err == nil {
			base = bases[0]
		}
	}
	if err != nil {
		return err
	}
	phase("mergeBase")
	if base.Hash == theirs.Hash {
		return nil // everything of the server is here
	}

	mine, err := changesBetween(base, ours)
	if err != nil {
		return err
	}
	incoming, err := changesBetween(base, theirs)
	if err != nil {
		return err
	}
	for p, change := range incoming {
		if own, ok := mine[p]; ok {
			if (own == nil) != (change == nil) || own != nil && (own.Hash != change.Hash || own.Mode != change.Mode) {
				return fmt.Errorf("conflict in %s", p)
			}
			delete(incoming, p)
		}
	}
	phase("compare")
	if err := unchanged(repo, dir, ours.TreeHash, incoming); err != nil {
		return err
	}
	phase("check")
	tree, err := rewrite(repo.Storer, ours.TreeHash, incoming)
	if err != nil {
		return err
	}
	phase("merge")

	// Files first, then the index, then the branch. A page saved between the check
	// above and its writing here is lost: whoever saves has to wait for the pull.
	written := map[string]os.FileInfo{}
	for p, change := range incoming {
		full := filepath.Join(dir, p)
		if change == nil {
			if err := os.Remove(full); err != nil {
				return err
			}
			continue
		}
		if written[p], err = writeFile(repo, full, change); err != nil {
			return err
		}
	}
	if err := updateIndex(repo, incoming, written); err != nil {
		return err
	}
	if err := commitTo(repo, "Merge the server's changes", tree, ours.Hash, theirs.Hash); err != nil {
		return err
	}
	phase("checkout")
	return nil
}

// unchanged fails if one of the paths differs from the index, or the index from
// the last commit: writing it would lose what was changed there. A commit that was
// cut off leaves its page in the index only.
func unchanged(repo *git.Repository, dir string, head plumbing.Hash, paths map[string]*object.TreeEntry) error {
	idx, err := repo.Storer.Index()
	if err != nil {
		return err
	}
	staged := make(map[string]*index.Entry, len(idx.Entries))
	for _, e := range idx.Entries {
		staged[e.Name] = e
	}
	seen := map[lookup]version{}
	for p, change := range paths {
		if change != nil && change.Mode != filemode.Regular && change.Mode != filemode.Executable {
			return fmt.Errorf("%s is not an ordinary file", p)
		}
		full, e := filepath.Join(dir, p), staged[p]
		committed, err := entryAt(repo.Storer, head, p, seen)
		if err != nil {
			return err
		}
		inIndex := version{}
		if e != nil {
			inIndex = version{e.Hash, e.Mode}
		}
		if inIndex != committed {
			return fmt.Errorf("%s has changes that are not committed", p)
		}
		info, err := os.Lstat(full)
		if errors.Is(err, os.ErrNotExist) && e == nil {
			continue
		}
		if err != nil || e == nil {
			return fmt.Errorf("%s has changes that are not committed", p)
		}
		if uint32(info.Size()) == e.Size && info.ModTime().Equal(e.ModifiedAt) {
			continue
		}
		data, err := os.ReadFile(full)
		if err != nil {
			return err
		}
		if plumbing.ComputeHash(plumbing.BlobObject, data) != e.Hash {
			return fmt.Errorf("%s has changes that are not committed", p)
		}
	}
	return nil
}

// writeFile returns the size and time of what it wrote. With atomic writes they are
// those of the new file before it takes the page's name, so nobody can have changed
// it. In place, a text saved between the last write and Stat is taken for this one.
func writeFile(repo *git.Repository, full string, change *object.TreeEntry) (info os.FileInfo, err error) {
	blob, err := repo.BlobObject(change.Hash)
	if err != nil {
		return nil, err
	}
	r, err := blob.Reader()
	if err != nil {
		return nil, err
	}
	defer r.Close()
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		return nil, err
	}
	// With atomic writes a page is never seen half written. It is not synced.
	to := full
	var f *os.File
	if s, ok := repo.Storer.(*wrapped); ok && s.atomic {
		if f, err = os.CreateTemp(s.gitDir, "tmp_page_*"); err == nil {
			to = f.Name()
		}
	} else {
		f, err = os.Create(full)
	}
	if err != nil {
		return nil, err
	}
	mode := os.FileMode(0o644)
	if change.Mode == filemode.Executable {
		mode = 0o755
	}
	err = f.Chmod(mode)
	if err == nil {
		_, err = io.Copy(f, r)
	}
	if err == nil {
		info, err = f.Stat()
	}
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err == nil && to != full {
		err = os.Rename(to, full)
	}
	return info, err
}

func changesBetween(from, to *object.Commit) (map[string]*object.TreeEntry, error) {
	a, err := from.Tree()
	if err != nil {
		return nil, err
	}
	b, err := to.Tree()
	if err != nil {
		return nil, err
	}
	diff, err := object.DiffTree(a, b)
	if err != nil {
		return nil, err
	}
	out := map[string]*object.TreeEntry{}
	for _, c := range diff {
		if c.From.Name != "" && c.From.Name != c.To.Name {
			out[c.From.Name] = nil
		}
		if c.To.Name != "" {
			entry := c.To.TreeEntry
			out[c.To.Name] = &entry
		}
	}
	return out, nil
}

// queue gives the newest commit first.
type queue []*object.Commit

func (q queue) Len() int           { return len(q) }
func (q queue) Less(i, j int) bool { return q[i].Committer.When.After(q[j].Committer.When) }
func (q queue) Swap(i, j int)      { q[i], q[j] = q[j], q[i] }
func (q *queue) Push(x any)        { *q = append(*q, x.(*object.Commit)) }
func (q *queue) Pop() any          { old := *q; x := old[len(old)-1]; *q = old[:len(old)-1]; return x }

const (
	ofA = 1 << iota
	ofB
	stale // an ancestor of a commit reached from both
)

// mergeBase finds the best common ancestor as git does. The first pass trusts the
// commit times only for its speed: with a wrong clock it can also find ancestors
// of the best one, and the second pass takes those out. Where histories crossed
// several are left. git then merges those first; here it is an error.
func mergeBase(repo *git.Repository, a, b *object.Commit) (*object.Commit, error) {
	found, _, err := common(repo, a, b)
	if err != nil {
		return nil, err
	}
	var best []*object.Commit
	for i, c := range found {
		redundant := false
		for j, other := range found {
			if i == j || redundant {
				continue
			}
			_, sides, err := common(repo, c, other)
			if err != nil {
				return nil, err
			}
			redundant = sides[c.Hash]&ofB != 0
		}
		if !redundant {
			best = append(best, c)
		}
	}
	if len(best) != 1 {
		return nil, fmt.Errorf("%d merge bases", len(best))
	}
	return best[0], nil
}

// common walks back from both commits, newest first, until all that is left are
// ancestors of commits reached from both. Those it returns, and from where each
// commit was reached. Every best common ancestor is among them whatever the
// clocks say, as the commits on the way to it are never stale.
func common(repo *git.Repository, a, b *object.Commit) ([]*object.Commit, map[plumbing.Hash]int, error) {
	shallow, err := repo.Storer.Shallow()
	if err != nil {
		return nil, nil, err
	}
	sides := map[plumbing.Hash]int{a.Hash: ofA}
	sides[b.Hash] |= ofB
	q := &queue{a, b}
	heap.Init(q)
	reached := map[plumbing.Hash]*object.Commit{}
	open := func(c *object.Commit) bool { return sides[c.Hash]&stale == 0 }
	for slices.ContainsFunc(*q, open) {
		c := heap.Pop(q).(*object.Commit)
		side := sides[c.Hash]
		if side == ofA|ofB {
			reached[c.Hash] = c
			side |= stale
		}
		for _, h := range c.ParentHashes {
			if sides[h]|side == sides[h] {
				continue
			}
			p, err := repo.CommitObject(h)
			if errors.Is(err, plumbing.ErrObjectNotFound) && slices.Contains(shallow, c.Hash) {
				continue // the end of a shallow clone
			}
			if err != nil {
				return nil, nil, err
			}
			sides[h] |= side
			heap.Push(q, p)
		}
	}
	var out []*object.Commit
	for h, c := range reached {
		if sides[h]&stale == 0 {
			out = append(out, c)
		}
	}
	return out, sides, nil
}

// preparePull makes a clone that is 50 commits behind, with one commit of its own.
func (r *run) preparePull(name string, phase func(string)) (*git.Repository, error) {
	if err := r.server("reset"); err != nil {
		return nil, err
	}
	repo, err := r.fresh(name)
	if err != nil {
		return nil, err
	}
	if err := edit(r.dir(name), r.page); err != nil {
		return nil, err
	}
	phase("committing first")
	if err := commitPage(repo, r.dir(name), r.page); err != nil {
		return nil, err
	}
	phase("preparing")
	if err := r.server("advance"); err != nil {
		return nil, err
	}
	return r.open(r.dir(name))
}

func pullOp(name string, fastBase, atomic bool) operation {
	return func(r *run) (func() error, error) {
		r.Atomic = r.Atomic || atomic
		repo, err := r.preparePull(name, func(string) {})
		if err != nil {
			return nil, err
		}
		return func() error {
			var start time.Time
			return pull(repo, r.dir(name), fastBase, func(part string) {
				if part == "start" {
					start = time.Now()
					return
				}
				r.phase(part, &start)
			})
		}, nil
	}
}
