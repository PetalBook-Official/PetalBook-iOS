package bind

import (
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"petalbook.app/core/client/phone/wire"
)

// newer makes every database of the accounts and the drafts in dir look as if a later app had made it.
func newer(t *testing.T, dir string) {
	t.Helper()
	found := 0
	err := filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.Name() != "local.db" {
			return err
		}
		found++
		out, err := exec.Command("sqlite3", p, "PRAGMA user_version = 99").CombinedOutput()
		if err != nil {
			t.Log(string(out))
			return err
		}
		// As a closed app leaves it: the system's sqlite3 keeps an empty log beside the file.
		for _, end := range []string{"-wal", "-shm"} {
			if err := os.Remove(p + end); err != nil && !os.IsNotExist(err) {
				return err
			}
		}
		return nil
	})
	if err != nil || found == 0 {
		t.Fatal(found, err)
	}
}

func contents(t *testing.T, dir string) string {
	t.Helper()
	all, err := filepath.Glob(filepath.Join(dir, "local.db*"))
	if err == nil && len(all) == 0 {
		all, err = filepath.Glob(filepath.Join(dir, "*", "local.db*"))
	}
	if err != nil {
		t.Fatal(err)
	}
	said := ""
	for _, p := range all {
		b, err := os.ReadFile(p)
		if err != nil {
			t.Fatal(err)
		}
		said += filepath.Base(p) + ":" + string(b)
	}
	return said
}

// What a later app made is said to be that, and not that something failed or that the disk is full.
func TestAnAccountOfANewerApp(t *testing.T) {
	s, dir := newShell(t), t.TempDir()
	s.do("", func(c int64) { s.b.Open(c, 1, options(dir, "http://127.0.0.1:1", "bo")) })
	s.do("", func(c int64) { s.b.Close(c, 1) })
	newer(t, dir)
	before := contents(t, dir)
	s.do("newer", func(c int64) { s.b.Open(c, 2, options(dir, "http://127.0.0.1:1", "bo")) })
	if contents(t, dir) != before {
		t.Error("the database was changed")
	}
}

func TestPagesOfANewerApp(t *testing.T) {
	s, dir := newShell(t), t.TempDir()
	s.openLocal("", 1, dir)
	s.do("", func(c int64) { s.b.Close(c, 1) })
	newer(t, dir)
	before := contents(t, dir)
	s.do("newer", func(c int64) { s.b.OpenLocal(c, 2, encode(wire.LocalOptions{Dir: dir, Lang: "en"})) })
	if contents(t, dir) != before {
		t.Error("the database was changed")
	}
}
