package bind

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"petalbook.app/core/client/phone"
	"petalbook.app/core/client/phone/wire"
)

func (s *shell) openLocal(code string, n int64, dir string) {
	s.t.Helper()
	s.do(code, func(c int64) { s.b.OpenLocal(c, n, encode(wire.LocalOptions{Dir: dir, Lang: "zh-Hans"})) })
}

// send makes a request with a JSON body and answers with its status and body.
func (s *shell) send(n int64, method, path, body string) (int, string) {
	s.t.Helper()
	req := encode(Request{Method: method, Path: path, Header: map[string]string{"Content-Type": "application/json"}})
	var r Response
	if err := json.Unmarshal([]byte(s.do("", func(c int64) { s.b.Handle(c, n, req, []byte(body)) })), &r); err != nil {
		s.t.Fatal(err)
	}
	defer s.b.CloseBody(r.Body)
	var all strings.Builder
	for {
		part := s.do("", func(c int64) { s.b.Read(c, r.Body, chunk) })
		if part == "" {
			return r.Status, all.String()
		}
		all.WriteString(part)
	}
}

// firstSpace is the id and the name of the only space.
func (s *shell) firstSpace(n int64) (id, name string) {
	s.t.Helper()
	r, text := s.get(n, "/device/api/spaces")
	var all struct {
		Spaces []struct{ ID, Name string }
	}
	if err := json.Unmarshal([]byte(text), &all); err != nil || r.Status != 200 || len(all.Spaces) != 1 {
		s.t.Fatalf("%d %s %v", r.Status, text, err)
	}
	return all.Spaces[0].ID, all.Spaces[0].Name
}

// texts is all that lies in the pages of a space.
func texts(t *testing.T, dir, space string) string {
	t.Helper()
	var all strings.Builder
	err := filepath.WalkDir(filepath.Join(dir, "spaces", space), func(p string, d os.DirEntry, err error) error {
		if err == nil && strings.HasSuffix(p, ".md") {
			b, rerr := os.ReadFile(p)
			all.Write(b)
			return rerr
		}
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	return all.String()
}

func TestPagesWithoutAnAccount(t *testing.T) {
	s, dir := newShell(t), t.TempDir()
	s.openLocal("", 1, dir)
	s.openLocal("open", 2, dir)
	if r, text := s.get(1, "/device/api/session"); r.Status != 200 || !strings.Contains(text, `"single"`) {
		t.Fatalf("%d %s", r.Status, text)
	}
	space, name := s.firstSpace(1)
	if name == "" || strings.ContainsAny(name, "abcdefghijklmnopqrstuvwxyz") {
		t.Errorf("the first space is %q, not in the language of the app", name)
	}
	if code, text := s.send(1, "POST", "/device/api/spaces/"+space+"/pages", `{"meta":{"title":"Fern"},"body":"Grows in the shade.\n"}`); code != 201 {
		t.Fatalf("%d %s", code, text)
	}
	// What only an account has.
	for what, f := range map[string]func(int64){
		"sign out": func(c int64) { s.b.SignOut(c, 1, "discard", "") },
		"spaces":   func(c int64) { s.b.Spaces(c, 1) },
		"keep":     func(c int64) { s.b.Keep(c, 1, space) },
		"drop":     func(c int64) { s.b.Drop(c, 1, space, true) },
		"export":   func(c int64) { s.b.Export(c, 1, space, filepath.Join(dir, "out")) },
		"sync":     func(c int64) { s.b.SyncNow(c, 1) },
	} {
		_, to := s.begin(f)
		if r := s.wait(to); r.fault == nil || r.fault.Code != "failed" {
			t.Errorf("%s: %+v", what, r)
		}
	}
	if s.b.State(1) != nil {
		t.Error("a state of the copies without an account")
	}
	s.b.Metered(1, true)
	s.b.Event(1, int(phone.NetworkBack))
	s.do("", func(c int64) { s.b.Close(c, 1) })
	s.do("closed", func(c int64) { s.b.Handle(c, 1, encode(Request{Method: "GET", Path: "/device/api/session"}), nil) })

	s.openLocal("", 3, dir)
	if again, _ := s.firstSpace(3); again != space {
		t.Errorf("%s, not %s", again, space)
	}
	if !strings.Contains(texts(t, dir, space), "Grows in the shade.") {
		t.Error("the page is gone")
	}
	s.do("", func(c int64) { s.b.Close(c, 3) })
	if s.changes.Load() != 0 || len(s.sends) != 0 {
		t.Error("it said or sent something")
	}
}

// Leaving the app brings what was typed to the files, and coming back ends the wait.
func TestLeavingTheAppWritesDraftsToTheirPages(t *testing.T) {
	s, dir := newShell(t), t.TempDir()
	s.openLocal("", 1, dir)
	space, _ := s.firstSpace(1)
	code, text := s.send(1, "POST", "/device/api/spaces/"+space+"/pages", `{"meta":{"title":"Moss"},"body":"First.\n"}`)
	var page struct {
		ID, Rev string
		Meta    map[string]any
	}
	if err := json.Unmarshal([]byte(text), &page); err != nil || code != 201 {
		t.Fatalf("%d %s %v", code, text, err)
	}
	id := page.ID
	if id == "" {
		id, _ = page.Meta["id"].(string)
	}
	draft := string(encode(map[string]any{"prev": "", "baseRev": page.Rev, "meta": page.Meta, "body": "Only typed.\n"}))
	if code, text := s.send(1, "PUT", "/device/api/spaces/"+space+"/pages/"+id+"/draft", draft); code != 200 {
		t.Fatalf("%d %s", code, text)
	}
	if strings.Contains(texts(t, dir, space), "Only typed.") {
		t.Fatal("the draft is in the file already, so this shows nothing")
	}
	s.do("cancelled", func(c int64) { s.b.Quiet(c, 1) }) // not left
	s.b.Event(1, int(phone.InBackground))
	s.do("", func(c int64) { s.b.Quiet(c, 1) })
	if !strings.Contains(texts(t, dir, space), "Only typed.") {
		t.Error("the draft is not in the file")
	}
	// It is still answered, and again after the app is back.
	for range 2 {
		if r, _ := s.get(1, "/device/api/session"); r.Status != 200 {
			t.Error(r.Status)
		}
		s.b.Event(1, int(phone.InFront))
	}
	s.do("cancelled", func(c int64) { s.b.Quiet(c, 1) })
	s.do("", func(c int64) { s.b.Close(c, 1) })
}

// A sign-out of the account beside them leaves the pages byte for byte.
func TestSigningOutLeavesThePagesOfTheDevice(t *testing.T) {
	s, root := newShell(t), t.TempDir()
	accounts, local := filepath.Join(root, "Engine"), filepath.Join(root, "Pages")
	if err := os.Mkdir(accounts, 0o700); err != nil {
		t.Fatal(err)
	}
	s.openLocal("", 1, local)
	s.do("", func(c int64) { s.b.Open(c, 2, options(accounts, "http://127.0.0.1:1", "bo")) })
	space, _ := s.firstSpace(1)
	if code, text := s.send(1, "POST", "/device/api/spaces/"+space+"/pages", `{"meta":{"title":"Ivy"},"body":"Climbs.\n"}`); code != 201 {
		t.Fatalf("%d %s", code, text)
	}
	s.b.Event(1, int(phone.InBackground))
	s.do("", func(c int64) { s.b.Quiet(c, 1) })
	look := func() map[string]string {
		all := map[string]string{}
		if err := filepath.WalkDir(local, func(p string, d os.DirEntry, err error) error {
			if err == nil && d.Type().IsRegular() && !strings.HasPrefix(p, filepath.Join(local, "state")) {
				b, rerr := os.ReadFile(p)
				all[p] = string(b)
				return rerr
			}
			return err
		}); err != nil {
			t.Fatal(err)
		}
		return all
	}
	before := look()
	s.do("", func(c int64) { s.b.SignOut(c, 2, "discard", "") })
	time.Sleep(20 * time.Millisecond)
	after := look()
	if len(before) == 0 || len(after) != len(before) {
		t.Errorf("%d files, and %d after", len(before), len(after))
	}
	for p, text := range before {
		if after[p] != text {
			t.Errorf("%s is another", p)
		}
	}
	s.do("", func(c int64) { s.b.Close(c, 1) })
}
