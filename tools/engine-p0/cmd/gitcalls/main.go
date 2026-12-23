// Command gitcalls opens a space with the engine itself on a Mac, and lists which git commands each operation starts,
// and whether the operation still works when no program can be started, as in an app on a phone.
package main

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"petalbook.app/core/engine/gitstore"
	"petalbook.app/core/engine/index"
	"petalbook.app/core/engine/page"
	"petalbook.app/core/engine/space"
)

func must[T any](v T, err error) T {
	if err != nil {
		panic(err)
	}
	return v
}

func main() {
	dir := must(os.MkdirTemp("", "engine-gitcalls-"))
	defer os.RemoveAll(dir)
	real := must(exec.LookPath("git"))
	log := filepath.Join(dir, "log")
	logging, refusing := filepath.Join(dir, "git-logging"), filepath.Join(dir, "git-refusing")
	must(0, os.WriteFile(logging, []byte(fmt.Sprintf("#!/bin/sh\nprintf '%%s\\n' \"$*\" >> '%s'\nexec '%s' \"$@\"\n", log, real)), 0o755))
	must(0, os.WriteFile(refusing, []byte("#!/bin/sh\necho 'operation not permitted' >&2\nexit 126\n"), 0o755))

	calls := func() string {
		b, _ := os.ReadFile(log)
		os.Remove(log)
		n := map[string]int{}
		for line := range strings.Lines(string(b)) {
			// "-C <dir> -c <setting> … <command> …"
			args := strings.Fields(line)
			for len(args) > 2 && (args[0] == "-C" || args[0] == "-c") {
				args = args[2:]
			}
			n[args[0]]++
		}
		var out []string
		for sub, k := range n {
			out = append(out, fmt.Sprintf("%s x%d", sub, k))
		}
		slices.Sort(out)
		if len(out) == 0 {
			return "none"
		}
		return strings.Join(out, ", ")
	}
	open := func(root string) (*space.Space, error) {
		// The committer waits an hour, so that its git is not counted with a save.
		return space.Open(space.Options{Root: root, Name: "P0", Committer: "P0 <p0@example.org>", CommitIdle: time.Hour, CommitMax: time.Hour})
	}
	by, ctx := space.Author{Name: "P0", Email: "p0@example.org"}, context.Background()

	for _, mode := range []string{"with git", "without git"} {
		fmt.Println("\n" + mode)
		root := filepath.Join(dir, strings.ReplaceAll(mode, " ", "-"))
		must(0, gitstore.SetProgram(logging))
		if mode == "without git" {
			must(0, gitstore.SetProgram(refusing))
			_, err := open(root)
			fmt.Printf("  %-28s %v\n", "open a new space", err)
			os.RemoveAll(root)
			must(0, gitstore.SetProgram(logging))
		}
		sp, err := open(root)
		if err != nil {
			panic(err)
		}
		if mode == "with git" {
			fmt.Printf("  %-28s %s\n", "open a new space", calls())
		}
		first := must(sp.Create(by, space.CreateInput{Meta: page.Meta{{Key: "title", Value: "First"}}, Body: "one\n"}))
		must(0, sp.Close())
		calls()
		if mode == "without git" {
			must(0, gitstore.SetProgram(refusing))
			_, err := open(root)
			fmt.Printf("  %-28s %v\n", "open it again", err)
			must(0, gitstore.SetProgram(logging))
		}
		sp = must(open(root))
		if mode == "with git" {
			fmt.Printf("  %-28s %s\n", "open it again", calls())
		} else {
			calls()
			must(0, gitstore.SetProgram(refusing)) // open already: what still works
		}
		var second *space.Page
		for _, op := range []struct {
			name string
			do   func() error
		}{
			{"read a page", func() error { _, err := sp.Get(first.ID); return err }},
			{"list and search", func() error { _, err := sp.List(index.Query{Text: "one"}); return err }},
			{"create a page", func() (err error) {
				second, err = sp.Create(by, space.CreateInput{Meta: page.Meta{{Key: "title", Value: "Second"}}, Body: "[First](First.md)\n"})
				return err
			}},
			{"save a page", func() error {
				p, err := sp.Get(first.ID)
				if err == nil {
					_, err = sp.Save(by, p.ID, p.Rev, p.Meta, "two\n")
				}
				return err
			}},
			{"rename a page (new title)", func() error {
				p, err := sp.Get(first.ID)
				if err == nil {
					_, err = sp.Update(by, p.ID, p.Rev, func(m page.Meta, b string) (page.Meta, string, error) {
						m[m.Index("title")].Value = "Renamed"
						return m, b, nil
					})
				}
				return err
			}},
			{"build the index again", func() error { _, err := sp.Reindex(); return err }},
			{"commit what was changed", sp.Flush},
			{"history of a page", func() error {
				items, _, err := sp.History(ctx, first.ID, 20, "")
				if err == nil && len(items) == 0 {
					err = fmt.Errorf("no history")
				}
				return err
			}},
			{"delete a page", func() error {
				if second == nil {
					return nil
				}
				return sp.Delete(by, second.ID)
			}},
			{"close", sp.Close},
		} {
			err := op.do()
			if mode == "with git" {
				must(0, err)
				fmt.Printf("  %-28s %s\n", op.name, calls())
			} else if err != nil {
				fmt.Printf("  %-28s fails: %v\n", op.name, err)
			} else {
				fmt.Printf("  %-28s works\n", op.name)
			}
		}
	}
}
