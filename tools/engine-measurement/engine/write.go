// What go-git does not offer, built from its plumbing.
package engine

import (
	"bytes"
	"container/heap"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"

	git "github.com/go-git/go-git/v5"
	"github.com/go-git/go-git/v5/plumbing"
	"github.com/go-git/go-git/v5/plumbing/filemode"
	"github.com/go-git/go-git/v5/plumbing/format/index"
	"github.com/go-git/go-git/v5/plumbing/format/packfile"
	"github.com/go-git/go-git/v5/plumbing/object"
	"github.com/go-git/go-git/v5/plumbing/protocol/packp"
	"github.com/go-git/go-git/v5/plumbing/storer"
	"github.com/go-git/go-git/v5/plumbing/transport"
	"github.com/go-git/go-git/v5/plumbing/transport/client"
)

type objects = storer.EncodedObjectStorer

func save(s objects, o interface {
	Encode(plumbing.EncodedObject) error
}) (plumbing.Hash, error) {
	e := s.NewEncodedObject()
	if err := o.Encode(e); err != nil {
		return plumbing.ZeroHash, err
	}
	return s.SetEncodedObject(e)
}

func saveBlob(s objects, data []byte) (plumbing.Hash, error) {
	e := s.NewEncodedObject()
	e.SetType(plumbing.BlobObject)
	w, err := e.Writer()
	if err != nil {
		return plumbing.ZeroHash, err
	}
	if _, err := w.Write(data); err != nil {
		return plumbing.ZeroHash, err
	}
	if err := w.Close(); err != nil {
		return plumbing.ZeroHash, err
	}
	return s.SetEncodedObject(e)
}

// rewrite returns the tree with the given paths set, or removed where the entry
// is nil. Trees off those paths are kept as they are. Zero means an empty tree.
func rewrite(s objects, tree plumbing.Hash, changes map[string]*object.TreeEntry) (plumbing.Hash, error) {
	entries := map[string]object.TreeEntry{}
	if tree != plumbing.ZeroHash {
		t, err := object.GetTree(s, tree)
		if err != nil {
			return plumbing.ZeroHash, err
		}
		for _, e := range t.Entries {
			entries[e.Name] = e
		}
	}
	below := map[string]map[string]*object.TreeEntry{}
	for p, change := range changes {
		name, rest, deeper := strings.Cut(p, "/")
		switch {
		case deeper:
			if below[name] == nil {
				below[name] = map[string]*object.TreeEntry{}
			}
			below[name][rest] = change
		case change == nil:
			delete(entries, name)
		default:
			entries[name] = object.TreeEntry{Name: name, Mode: change.Mode, Hash: change.Hash}
		}
	}
	for name, sub := range below {
		var old plumbing.Hash
		if e, ok := entries[name]; ok && e.Mode == filemode.Dir {
			old = e.Hash
		}
		hash, err := rewrite(s, old, sub)
		if err != nil {
			return plumbing.ZeroHash, err
		}
		if hash == plumbing.ZeroHash {
			delete(entries, name)
		} else {
			entries[name] = object.TreeEntry{Name: name, Mode: filemode.Dir, Hash: hash}
		}
	}
	if len(entries) == 0 {
		return plumbing.ZeroHash, nil
	}
	t := &object.Tree{}
	for _, e := range entries {
		t.Entries = append(t.Entries, e)
	}
	slices.SortFunc(t.Entries, func(a, b object.TreeEntry) int {
		return strings.Compare(sortName(a), sortName(b))
	})
	return save(s, t)
}

// Git orders a folder as if its name ended in a slash.
func sortName(e object.TreeEntry) string {
	if e.Mode == filemode.Dir {
		return e.Name + "/"
	}
	return e.Name
}

// updateIndex records the changes, with the size and time each file had when its
// contents were read or written. Looked up here instead, they could be those of a
// text saved since, which would then never be seen as a change.
func updateIndex(repo *git.Repository, changes map[string]*object.TreeEntry, infos map[string]os.FileInfo) error {
	idx, err := repo.Storer.Index()
	if err != nil {
		return err
	}
	at := make(map[string]int, len(idx.Entries))
	for i, e := range idx.Entries {
		at[e.Name] = i
	}
	removed := map[string]bool{}
	for p, change := range changes {
		if change == nil {
			removed[p] = true
			continue
		}
		info := infos[p]
		e := &index.Entry{Name: p}
		if i, ok := at[p]; ok {
			e = idx.Entries[i]
		} else {
			idx.Entries = append(idx.Entries, e)
		}
		e.Hash, e.Mode, e.Size, e.ModifiedAt = change.Hash, change.Mode, uint32(info.Size()), info.ModTime()
	}
	idx.Entries = slices.DeleteFunc(idx.Entries, func(e *index.Entry) bool { return removed[e.Name] })
	slices.SortFunc(idx.Entries, func(a, b *index.Entry) int { return strings.Compare(a.Name, b.Name) })
	return repo.Storer.SetIndex(idx)
}

// commitTo writes a commit and moves the current branch to it.
func commitTo(repo *git.Repository, message string, tree plumbing.Hash, parents ...plumbing.Hash) error {
	sig := signature()
	hash, err := save(repo.Storer, &object.Commit{
		Author: *sig, Committer: *sig, Message: message, TreeHash: tree, ParentHashes: parents,
	})
	if err != nil {
		return err
	}
	head, err := repo.Head()
	if err != nil {
		return err
	}
	return repo.Storer.SetReference(plumbing.NewHashReference(head.Name(), hash))
}

func headCommit(repo *git.Repository) (*object.Commit, error) {
	head, err := repo.Head()
	if err != nil {
		return nil, err
	}
	return repo.CommitObject(head.Hash())
}

var errKeepsChanging = errors.New("the page changes all the time")

// readPage reads a page and tells the size and time that belong to what was read.
// It is nil if there is no page.
func readPage(full string) ([]byte, os.FileInfo, error) {
	for range 3 {
		before, err := os.Lstat(full)
		if errors.Is(err, fs.ErrNotExist) {
			return nil, nil, nil
		}
		if err != nil {
			return nil, nil, err
		}
		if !before.Mode().IsRegular() {
			return nil, nil, fmt.Errorf("%s is not an ordinary file", full)
		}
		data, err := os.ReadFile(full)
		if err != nil && !errors.Is(err, fs.ErrNotExist) {
			return nil, nil, err
		}
		if err == nil && still(full, before) {
			return data, before, nil
		}
	}
	return nil, nil, errKeepsChanging
}

// still tells whether the file has the size and time it had before; nil is no file.
func still(full string, before os.FileInfo) bool {
	now, err := os.Lstat(full)
	if before == nil || err != nil {
		return before == nil && errors.Is(err, fs.ErrNotExist)
	}
	return now.Size() == before.Size() && now.ModTime().Equal(before.ModTime())
}

// addPage stages a page with go-git. That looks up size and time after it read the
// page, so a text saved in between would be taken for the one it staged. If the
// page did not stand still, it is staged again, then always without go-git's look at
// all files: by the wrong size and time that would find the page unchanged.
func addPage(tree *git.Worktree, page string, skipStatus bool) error {
	full := filepath.Join(tree.Filesystem.Root(), page)
	for range 3 {
		before, err := os.Lstat(full)
		if err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		if err := tree.AddWithOptions(&git.AddOptions{Path: page, SkipStatus: skipStatus}); err != nil {
			return err
		}
		if still(full, before) {
			return nil
		}
		skipStatus = true
	}
	return errKeepsChanging
}

// commitPage commits one page, changed or deleted, without looking at any other
// file. It does not do symbolic links.
func commitPage(repo *git.Repository, dir, page string) error {
	head, err := headCommit(repo)
	if err != nil {
		return err
	}
	changes := map[string]*object.TreeEntry{page: nil}
	data, info, err := readPage(filepath.Join(dir, page))
	if err != nil {
		return err
	}
	if info != nil {
		mode := filemode.Regular
		old, err := entryAt(repo.Storer, head.TreeHash, page, map[lookup]version{})
		if err != nil {
			return err
		}
		if old.mode == filemode.Executable {
			mode = old.mode
		}
		blob, err := saveBlob(repo.Storer, data)
		if err != nil {
			return err
		}
		changes[page] = &object.TreeEntry{Mode: mode, Hash: blob}
	}
	tree, err := rewrite(repo.Storer, head.TreeHash, changes)
	if err != nil {
		return err
	}
	if err := updateIndex(repo, changes, map[string]os.FileInfo{page: info}); err != nil {
		return err
	}
	return commitTo(repo, "Change a page", tree, head.Hash)
}

type lookup struct {
	tree plumbing.Hash
	path string
}

type version struct {
	hash plumbing.Hash
	mode filemode.FileMode
}

// entryAt gives what is at a path below a tree, the zero version if nothing is.
func entryAt(s objects, tree plumbing.Hash, p string, seen map[lookup]version) (version, error) {
	key := lookup{tree, p}
	if v, ok := seen[key]; ok {
		return v, nil
	}
	t, err := object.GetTree(s, tree)
	if err != nil {
		return version{}, err
	}
	name, rest, deeper := strings.Cut(p, "/")
	var found version
	for _, e := range t.Entries {
		if e.Name != name {
			continue
		}
		if !deeper {
			found = version{e.Hash, e.Mode}
		} else if e.Mode == filemode.Dir {
			if found, err = entryAt(s, e.Hash, rest, seen); err != nil {
				return version{}, err
			}
		}
		break
	}
	seen[key] = found
	return found, nil
}

// files lists every file below a tree.
func files(s objects, tree plumbing.Hash, prefix string, into map[string]plumbing.Hash) error {
	t, err := object.GetTree(s, tree)
	if err != nil {
		return err
	}
	for _, e := range t.Entries {
		p := path.Join(prefix, e.Name)
		if e.Mode == filemode.Dir {
			if err := files(s, e.Hash, p, into); err != nil {
				return err
			}
		} else {
			into[p] = e.Hash
		}
	}
	return nil
}

// scan is git status without ignore rules: staged, changed, deleted and new files.
func scan(repo *git.Repository, dir string) (map[string]string, error) {
	head, err := headCommit(repo)
	if err != nil {
		return nil, err
	}
	committed := map[string]plumbing.Hash{}
	if err := files(repo.Storer, head.TreeHash, "", committed); err != nil {
		return nil, err
	}
	idx, err := repo.Storer.Index()
	if err != nil {
		return nil, err
	}
	changes := map[string]string{}
	staged := make(map[string]*index.Entry, len(idx.Entries))
	for _, e := range idx.Entries {
		staged[e.Name] = e
		if committed[e.Name] != e.Hash {
			changes[e.Name] = "staged"
		}
	}
	for p := range committed {
		if staged[p] == nil {
			changes[p] = "staged deletion"
		}
	}
	found := 0
	err = filepath.WalkDir(dir, func(full string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			if d.Name() == ".git" {
				return filepath.SkipDir
			}
			return nil
		}
		rel, err := filepath.Rel(dir, full)
		if err != nil {
			return err
		}
		p := filepath.ToSlash(rel)
		e := staged[p]
		if e == nil {
			changes[p] = "new"
			return nil
		}
		found++
		info, err := d.Info()
		if err != nil {
			return err
		}
		if uint32(info.Size()) == e.Size && info.ModTime().Equal(e.ModifiedAt) {
			return nil
		}
		data, err := os.ReadFile(full)
		if err != nil {
			return err
		}
		if plumbing.ComputeHash(plumbing.BlobObject, data) != e.Hash {
			changes[p] = "changed"
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	if found < len(staged) {
		for p := range staged {
			if _, err := os.Lstat(filepath.Join(dir, p)); errors.Is(err, fs.ErrNotExist) {
				changes[p] = "deleted"
			}
		}
	}
	return changes, nil
}

// pushHead sends the local commits the server does not have, with what differs
// from the trees of their parents. Which those are it knows from the branch as
// last fetched; the server refuses the push if it has moved since. If what was
// fetched is not merged yet, the push would throw the server's commits away: a
// server takes that by default, so it is refused here.
func pushHead(repo *git.Repository) error {
	head, err := repo.Head()
	if err != nil {
		return err
	}
	tracking := plumbing.NewRemoteReferenceName("origin", head.Name().Short())
	server, err := repo.Reference(tracking, true)
	if err != nil {
		return err
	}
	if head.Hash() == server.Hash() {
		return nil
	}
	commits, merged, err := unsent(repo, head.Hash(), server.Hash())
	if err != nil {
		return err
	}
	if !merged {
		return errNotMerged
	}
	var send []plumbing.Hash
	for _, commit := range commits {
		send = append(send, commit.Hash)
		// Of a merge the last parent is the server's; what the others add is sent with them.
		old := plumbing.ZeroHash
		if n := commit.NumParents(); n > 0 {
			parent, err := commit.Parent(n - 1)
			if err != nil {
				return err
			}
			old = parent.TreeHash
		}
		if err := newObjects(repo.Storer, old, commit.TreeHash, &send); err != nil {
			return err
		}
	}

	remote, err := repo.Remote("origin")
	if err != nil {
		return err
	}
	endpoint, err := transport.NewEndpoint(remote.Config().URLs[0])
	if err != nil {
		return err
	}
	c, err := client.NewClient(endpoint)
	if err != nil {
		return err
	}
	session, err := c.NewReceivePackSession(endpoint, nil)
	if err != nil {
		return err
	}
	defer session.Close()
	advertised, err := session.AdvertisedReferences()
	if err != nil {
		return err
	}
	req := packp.NewReferenceUpdateRequestFromCapabilities(advertised.Capabilities)
	slices.SortFunc(send, func(a, b plumbing.Hash) int { return bytes.Compare(a[:], b[:]) })
	send = slices.Compact(send)
	req.Commands = []*packp.Command{{Name: head.Name(), Old: server.Hash(), New: head.Hash()}}
	var pack bytes.Buffer
	if _, err := packfile.NewEncoder(&pack, repo.Storer, false).Encode(send, 10); err != nil {
		return err
	}
	req.Packfile = io.NopCloser(&pack)
	report, err := session.ReceivePack(context.Background(), req)
	if err != nil {
		return err
	}
	// No answer, or none about the branch, is not a success. go-git's push takes it for one.
	// "ng <branch> ok" still passes, as go-git keeps only the reason.
	if report == nil {
		return errNoAnswer
	}
	if err := report.Error(); err != nil {
		return err
	}
	if !slices.ContainsFunc(report.CommandStatuses, func(s *packp.CommandStatus) bool { return s.ReferenceName == head.Name() }) {
		return errNoAnswer
	}
	return repo.Storer.SetReference(plumbing.NewHashReference(tracking, head.Hash()))
}

var errNoAnswer = errors.New("the server did not say that it took the push")

var errNotMerged = errors.New("the server has commits that are not merged here")

// unsent lists the commits that are reached from ours and not from theirs, and
// tells whether theirs is among the ancestors of ours. Like mergeBase it goes
// newest first; a wrong clock makes the list longer, not the answer wrong, as
// every commit between ours and theirs is looked at.
func unsent(repo *git.Repository, ours, theirs plumbing.Hash) (out []*object.Commit, merged bool, err error) {
	known := map[plumbing.Hash]bool{ours: false}
	known[theirs] = true
	q := &queue{}
	popped := map[plumbing.Hash]bool{}
	open := 0 // commits in the queue the server may not have
	add := func(h plumbing.Hash) error {
		c, err := repo.CommitObject(h)
		if errors.Is(err, plumbing.ErrObjectNotFound) {
			return nil // the end of a shallow clone
		}
		if err != nil {
			return err
		}
		if !known[h] {
			open++
		}
		heap.Push(q, c)
		return nil
	}
	for h := range known {
		if err := add(h); err != nil {
			return nil, false, err
		}
	}
	for open > 0 {
		c := heap.Pop(q).(*object.Commit)
		popped[c.Hash] = true
		mine := !known[c.Hash]
		if mine {
			open--
			out = append(out, c)
		}
		for _, h := range c.ParentHashes {
			merged = merged || mine && h == theirs
			was, seen := known[h]
			switch {
			case !seen:
				known[h] = !mine
				if err := add(h); err != nil {
					return nil, false, err
				}
			case !mine && !was:
				known[h] = true
				if !popped[h] { // otherwise a clock was wrong, and it is sent once more than needed
					open--
				}
			}
		}
	}
	return out, merged, nil
}

func newObjects(s objects, old, now plumbing.Hash, send *[]plumbing.Hash) error {
	if old == now {
		return nil
	}
	*send = append(*send, now)
	before := map[string]object.TreeEntry{}
	if old != plumbing.ZeroHash {
		t, err := object.GetTree(s, old)
		if err != nil {
			return err
		}
		for _, e := range t.Entries {
			before[e.Name] = e
		}
	}
	t, err := object.GetTree(s, now)
	if err != nil {
		return err
	}
	for _, e := range t.Entries {
		was := before[e.Name]
		if was.Hash == e.Hash {
			continue
		}
		if e.Mode != filemode.Dir {
			*send = append(*send, e.Hash)
			continue
		}
		if was.Mode != filemode.Dir {
			was.Hash = plumbing.ZeroHash
		}
		if err := newObjects(s, was.Hash, e.Hash, send); err != nil {
			return err
		}
	}
	return nil
}
