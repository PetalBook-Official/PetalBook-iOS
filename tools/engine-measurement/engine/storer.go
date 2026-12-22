package engine

// go-git rewrites .git/index and the branch files in place, so a process that is
// ended during the write leaves half a file. With Config.Atomic both are written
// beside the old file, synced and renamed over it, and new objects are synced
// before the index and the branch name them. Packs that a fetch brings are not.
// The same wrapper stops an operation that runs past its time limit.

import (
	"bytes"
	"errors"
	"io"
	"os"
	"path/filepath"
	"time"

	"github.com/go-git/go-billy/v5/osfs"
	git "github.com/go-git/go-git/v5"
	"github.com/go-git/go-git/v5/plumbing"
	"github.com/go-git/go-git/v5/plumbing/cache"
	"github.com/go-git/go-git/v5/plumbing/format/index"
	"github.com/go-git/go-git/v5/storage"
	"github.com/go-git/go-git/v5/storage/filesystem"
)

var errStopped = errors.New("time limit reached")

type wrapped struct {
	*filesystem.Storage
	gitDir   string
	atomic   bool
	deadline time.Time
	stopped  bool
}

func openStore(dir string, atomic bool, deadline time.Time) (*git.Repository, *wrapped, error) {
	tree := osfs.New(dir)
	dot, err := tree.Chroot(".git")
	if err != nil {
		return nil, nil, err
	}
	s := &wrapped{
		Storage: filesystem.NewStorage(dot, cache.NewObjectLRUDefault()),
		gitDir:  filepath.Join(dir, ".git"), atomic: atomic, deadline: deadline,
	}
	repo, err := git.Open(s, tree)
	return repo, s, err
}

// open is go-git's own PlainOpen unless the writes are to be atomic.
func (r *run) open(dir string) (*git.Repository, error) {
	if !r.Atomic {
		return git.PlainOpen(dir)
	}
	repo, _, err := openStore(dir, true, time.Time{})
	return repo, err
}

func (s *wrapped) EncodedObject(t plumbing.ObjectType, h plumbing.Hash) (plumbing.EncodedObject, error) {
	if !s.deadline.IsZero() && time.Now().After(s.deadline) {
		s.stopped = true
		return nil, errStopped
	}
	return s.Storage.EncodedObject(t, h)
}

func (s *wrapped) SetEncodedObject(o plumbing.EncodedObject) (plumbing.Hash, error) {
	hash, err := s.Storage.SetEncodedObject(o)
	if err != nil || !s.atomic {
		return hash, err
	}
	name := hash.String()
	f, err := os.Open(filepath.Join(s.gitDir, "objects", name[:2], name[2:]))
	if errors.Is(err, os.ErrNotExist) {
		return hash, nil // it was in a pack already
	}
	if err != nil {
		return hash, err
	}
	defer f.Close()
	return hash, f.Sync()
}

// replace writes a file of the .git folder in one step.
func (s *wrapped) replace(name, prefix string, data []byte) error {
	to := filepath.Join(s.gitDir, filepath.FromSlash(name))
	if err := os.MkdirAll(filepath.Dir(to), 0o755); err != nil {
		return err
	}
	f, err := os.CreateTemp(s.gitDir, prefix+"*")
	if err != nil {
		return err
	}
	_, err = f.Write(data)
	if err == nil {
		err = f.Sync()
	}
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err == nil {
		err = os.Rename(f.Name(), to)
	}
	if err != nil {
		os.Remove(f.Name())
	}
	return err
}

func (s *wrapped) SetIndex(idx *index.Index) error {
	if !s.atomic {
		return s.Storage.SetIndex(idx)
	}
	var data bytes.Buffer
	if err := index.NewEncoder(io.Writer(&data)).Encode(idx); err != nil {
		return err
	}
	return s.replace("index", "tmp_index_", data.Bytes())
}

func (s *wrapped) SetReference(ref *plumbing.Reference) error {
	if !s.atomic || ref.Type() != plumbing.HashReference {
		return s.Storage.SetReference(ref)
	}
	return s.replace(ref.Name().String(), "tmp_ref_", []byte(ref.Hash().String()+"\n"))
}

// CheckAndSetReference takes no lock: the engine is the only writer.
func (s *wrapped) CheckAndSetReference(ref, old *plumbing.Reference) error {
	if !s.atomic || ref == nil {
		return s.Storage.CheckAndSetReference(ref, old)
	}
	if old != nil {
		now, err := s.Storage.Reference(old.Name())
		if err != nil && !errors.Is(err, plumbing.ErrReferenceNotFound) {
			return err
		}
		if now != nil && now.Hash() != old.Hash() {
			return storage.ErrReferenceHasChanged
		}
	}
	return s.SetReference(ref)
}
