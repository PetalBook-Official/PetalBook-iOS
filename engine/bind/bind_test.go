package bind

import (
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"petalbook.app/core/client/copies"
	"petalbook.app/core/client/copies/copiestest"
	"petalbook.app/core/client/phone"
)

type result struct {
	fault  *Fault
	answer string
}

// shell is an app around Bind.
type shell struct {
	t       *testing.T
	b       *Bind
	mu      sync.Mutex
	last    int64
	waiting map[int64]chan result
	token   string // the answer, as JSON
	changes atomic.Int64
}

func newShell(t *testing.T) *shell {
	s := &shell{t: t, waiting: map[int64]chan result{}, token: `{}`}
	s.b = New(s)
	t.Cleanup(func() {
		for end := time.Now().Add(5 * time.Second); s.b.Held() > 0 && time.Now().Before(end); time.Sleep(5 * time.Millisecond) {
		}
		if n := s.b.Held(); n != 0 {
			t.Errorf("%d things are left", n)
		}
	})
	return s
}

func (s *shell) Done(call int64, fault, answer []byte) {
	s.mu.Lock()
	to := s.waiting[call]
	delete(s.waiting, call)
	s.mu.Unlock()
	if to == nil {
		s.t.Errorf("call %d is done twice", call)
		return
	}
	r := result{answer: string(answer)}
	if fault != nil {
		r.fault = &Fault{}
		if err := json.Unmarshal(fault, r.fault); err != nil {
			s.t.Error(err)
		}
	}
	to <- r
}

func (s *shell) Token(_, request int64, _ bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	go s.b.Token(request, []byte(s.token))
}

func (s *shell) Changed(int64) { s.changes.Add(1) }

func (s *shell) says(token string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.token = token
}

func (s *shell) begin(f func(call int64)) (int64, chan result) {
	s.mu.Lock()
	s.last++
	n, to := s.last, make(chan result, 1)
	s.waiting[n] = to
	s.mu.Unlock()
	f(n)
	return n, to
}

func (s *shell) wait(to chan result) result {
	s.t.Helper()
	select {
	case r := <-to:
		return r
	case <-time.After(30 * time.Second):
		s.t.Fatal("no answer")
		return result{}
	}
}

// do makes a call that ends with this code, "" for none.
func (s *shell) do(code string, f func(call int64)) string {
	s.t.Helper()
	_, to := s.begin(f)
	r := s.wait(to)
	switch {
	case r.fault == nil && code != "":
		s.t.Fatalf("no error, not %s: %s", code, r.answer)
	case r.fault != nil && r.fault.Code != code:
		s.t.Fatalf("%+v, not %q", r.fault, code)
	}
	return r.answer
}

func (s *shell) state(n int64) (st phone.State) {
	s.t.Helper()
	if err := json.Unmarshal(s.b.State(n), &st); err != nil {
		s.t.Fatal(err)
	}
	return st
}

func (s *shell) until(n int64, what string, ok func(phone.State) bool) {
	s.t.Helper()
	for end := time.Now().Add(30 * time.Second); !ok(s.state(n)); time.Sleep(5 * time.Millisecond) {
		if time.Now().After(end) {
			s.t.Fatalf("not %s: %+v", what, s.state(n))
		}
	}
}

func kept(s phone.State) bool { return len(s.Spaces) == 1 && s.Spaces[0].State == copies.StateOK }

func (s *shell) get(n int64, path string) (Response, string) {
	s.t.Helper()
	req := encode(Request{Method: "GET", Path: path, Header: map[string]string{"Accept": "*/*"}})
	var r Response
	if err := json.Unmarshal([]byte(s.do("", func(c int64) { s.b.Handle(c, n, req) })), &r); err != nil {
		s.t.Fatal(err)
	}
	var all strings.Builder
	for {
		part := s.do("", func(c int64) { s.b.Read(c, r.Body, 1000) })
		if part == "" {
			break
		}
		if len(part) > 1000 {
			s.t.Errorf("%d bytes at once", len(part))
		}
		all.WriteString(part)
	}
	s.b.CloseBody(r.Body)
	return r, all.String()
}

func options(dir, origin, person string) []byte {
	return encode(Options{Dir: dir, Origin: origin, Person: person, Name: person, Device: "phone", Version: "0.1.0", OS: "26.1", Bridge: 1})
}

func server(t *testing.T) (*copiestest.Server, *copiestest.Space, string) {
	srv := copiestest.New(t)
	sp := srv.AddSpace("SPACE00001", "Work", "bo", false)
	sp.Outside(func(root string) {
		text := "---\nid: AAAAAAAAA1\ntitle: One\n---\n" + strings.Repeat("The heliotrope grows.\n", 2000)
		if err := os.WriteFile(filepath.Join(root, "One.md"), []byte(text), 0o644); err != nil {
			t.Fatal(err)
		}
		for _, args := range [][]string{{"add", "-A"}, {"-c", "user.name=T", "-c", "user.email=t@example.org", "commit", "-qm", "outside"}} {
			c := exec.Command("git", args...)
			c.Dir = root
			if out, err := c.CombinedOutput(); err != nil {
				t.Fatalf("%v: %s", err, out)
			}
		}
	})
	return srv, sp, srv.Token("bo")
}

func TestKeptReadWithoutANetworkAndSignedOut(t *testing.T) {
	srv, sp, tok := server(t)
	s, dir := newShell(t), t.TempDir()
	s.says(`{"token":"` + tok + `"}`)
	s.do("", func(c int64) { s.b.Open(c, 1, options(dir, srv.URL, "bo")) })
	s.do("open", func(c int64) { s.b.Open(c, 2, options(dir, srv.URL, "bo")) })
	if offers := s.do("", func(c int64) { s.b.Spaces(c, 1) }); !strings.Contains(offers, `"Space":"SPACE00001"`) {
		t.Fatal(offers)
	}
	id := s.do("", func(c int64) { s.b.Keep(c, 1, sp.ID) })
	s.until(1, "kept", kept)
	if s.changes.Load() == 0 {
		t.Error("no word of a change")
	}
	s.do("", func(c int64) { s.b.SyncNow(c, 1) })
	if c := srv.Clients(); !slices.ContainsFunc(c, func(h string) bool { return strings.HasPrefix(h, "ios/0.1.0 (os 26.1; bridge 1; engine ") }) {
		t.Errorf("%q", c)
	}

	srv.CloseClientConnections()
	srv.Close()
	r, text := s.get(1, "/device/api/spaces/"+id+"/pages/AAAAAAAAA1")
	if r.Status != 200 || strings.Count(text, "heliotrope") < 2000 {
		t.Fatalf("%d, %d bytes", r.Status, len(text))
	}
	if r, _ := s.get(1, "/elsewhere"); r.Status != 404 {
		t.Errorf("%d", r.Status)
	}
	s.do("offline", func(c int64) { s.b.Spaces(c, 1) })

	s.do("", func(c int64) { s.b.SignOut(c, 1) })
	if left, err := os.ReadDir(dir); err != nil || len(left) != 0 {
		t.Errorf("%v %v", left, err)
	}
	s.do("closed", func(c int64) { s.b.Spaces(c, 1) })
	if s.b.State(1) != nil {
		t.Error("a state of no engine")
	}
}

func TestWhatTheAppSaysOfItsToken(t *testing.T) {
	srv, _, tok := server(t)
	s := newShell(t)
	s.do("", func(c int64) { s.b.Open(c, 1, options(t.TempDir(), srv.URL, "bo")) })
	s.do("offline", func(c int64) { s.b.Spaces(c, 1) })
	s.says(`{"notNow":true}`)
	s.do("not_now", func(c int64) { s.b.Spaces(c, 1) })
	s.until(1, "locked", func(st phone.State) bool { return st.Reason == phone.ReasonLocked })
	s.says(`{"ended":{"code":"token_revoked","message":"over","copies":"keep"}}`)
	_, to := s.begin(func(c int64) { s.b.Spaces(c, 1) })
	if r := s.wait(to); r.fault == nil || r.fault.Code != "ended" || r.fault.Server != "token_revoked" {
		t.Errorf("%+v", r)
	}
	s.says(`{"token":"` + srv.Token("kim") + `"}`)
	s.do("other_person", func(c int64) { s.b.Spaces(c, 1) })
	s.says(`{"token":"` + tok + `"}`)
	s.do("", func(c int64) { s.b.Spaces(c, 1) })
	s.do("", func(c int64) { s.b.Close(c, 1) })
	s.b.Token(99, []byte(`{}`)) // nobody asked
}

func TestPausedAndResumed(t *testing.T) {
	srv, sp, tok := server(t)
	s := newShell(t)
	s.says(`{"token":"` + tok + `"}`)
	s.do("", func(c int64) { s.b.Open(c, 1, options(t.TempDir(), srv.URL, "bo")) })
	paused := func(st phone.State) bool { return st.Reason == phone.ReasonPaused }
	s.do("cancelled", func(c int64) { s.b.Quiet(c, 1) }) // of an engine that goes on
	s.b.Event(1, int(phone.InBackground))
	if !paused(s.state(1)) {
		t.Fatal("not paused at once")
	}
	s.do("", func(c int64) { s.b.Quiet(c, 1) })
	s.do("paused", func(c int64) { s.b.Keep(c, 1, sp.ID) })
	s.b.Resume(1)
	// Whatever the threads do, the last word counts.
	for i := range 300 {
		s.b.Event(1, int(phone.InBackground))
		_, a := s.begin(func(c int64) { s.b.Quiet(c, 1) })
		if i%2 == 0 {
			s.b.Event(1, int(phone.InFront))
		}
		if r := s.wait(a); r.fault != nil && r.fault.Code != "cancelled" {
			t.Fatalf("%+v", r.fault)
		}
		if paused(s.state(1)) != (i%2 == 1) {
			t.Fatalf("round %d: %+v", i, s.state(1))
		}
	}
	s.b.Resume(1)
	// Paused anew before the first wait is answered: that one was cancelled, and
	// the engine is not closed.
	for range 200 {
		_, asking := s.begin(func(c int64) { s.b.Spaces(c, 1) })
		s.b.Event(1, int(phone.InBackground))
		_, a := s.begin(func(c int64) { s.b.Quiet(c, 1) })
		s.b.Resume(1)
		s.b.Event(1, int(phone.InBackground))
		if r := s.wait(a); r.fault != nil && r.fault.Code != "cancelled" {
			t.Fatalf("%+v", r.fault)
		}
		if !paused(s.state(1)) {
			t.Fatal("not paused")
		}
		s.wait(asking)
		s.b.Resume(1)
	}
	s.do("", func(c int64) { s.b.Keep(c, 1, sp.ID) })
	s.until(1, "kept", kept)
	s.do("", func(c int64) { s.b.Close(c, 1) })
}

// From two threads, too, State is what the bind takes it for.
func TestPausedFromTwoThreads(t *testing.T) {
	s := newShell(t)
	s.do("", func(c int64) { s.b.Open(c, 1, options(t.TempDir(), "http://127.0.0.1:1", "bo")) })
	e := s.b.engine(1)
	for range 5000 {
		var both sync.WaitGroup
		both.Go(func() { s.b.Event(1, int(phone.InFront)) })
		both.Go(func() { s.b.Event(1, int(phone.InBackground)) })
		both.Wait()
		if (e.paused != nil) != (e.State().Reason == phone.ReasonPaused) {
			t.Fatalf("%v, but %q", e.paused != nil, e.State().Reason)
		}
	}
	s.do("", func(c int64) { s.b.Close(c, 1) })
}

func TestCutShort(t *testing.T) {
	srv, sp, tok := server(t)
	s := newShell(t)
	s.says(`{"token":"` + tok + `"}`)
	s.do("", func(c int64) { s.b.Open(c, 1, options(t.TempDir(), srv.URL, "bo")) })
	id := s.do("", func(c int64) { s.b.Keep(c, 1, sp.ID) })
	s.until(1, "kept", kept)
	page := encode(Request{Method: "GET", Path: "/device/api/spaces/" + id + "/pages/AAAAAAAAA1"})
	begin := func() int64 {
		var r Response
		if err := json.Unmarshal([]byte(s.do("", func(c int64) { s.b.Handle(c, 1, page) })), &r); err != nil {
			t.Fatal(err)
		}
		s.do("", func(c int64) { s.b.Read(c, r.Body, 10) })
		return r.Body
	}
	// A read that is cancelled ends the body, also one that has not begun.
	n := begin()
	call, to := s.begin(func(c int64) { s.b.Read(c, n, 10) })
	s.b.Cancel(call)
	s.wait(to)
	s.b.CloseBody(n)
	s.do("closed", func(c int64) { s.b.Read(c, n, 10) })
	// A call to a server that says nothing.
	hold := make(chan struct{})
	srv.Always(copiestest.List, copiestest.Fault{Before: func() { <-hold }})
	call, to = s.begin(func(c int64) { s.b.Spaces(c, 1) })
	time.Sleep(50 * time.Millisecond)
	s.b.Cancel(call)
	if r := s.wait(to); r.fault == nil || r.fault.Code != "cancelled" {
		t.Errorf("%+v", r)
	}
	// The engine closes with a body open, and under a call.
	n = begin()
	_, to = s.begin(func(c int64) { s.b.Spaces(c, 1) })
	time.Sleep(50 * time.Millisecond)
	s.do("", func(c int64) { s.b.Close(c, 1) })
	if r := s.wait(to); r.fault == nil || r.fault.Code != "closed" {
		t.Errorf("%+v", r.fault)
	}
	close(hold)
	s.do("closed", func(c int64) { s.b.Read(c, n, 1<<20) })
	s.b.CloseBody(n)
}

func TestFaults(t *testing.T) {
	if f := faultOf(t.Context(), &copies.Refusal{Status: 403, Code: "feature_off", Msg: "off"}); f.Code != "refused" || f.Server != "feature_off" {
		t.Errorf("%+v", f)
	}
	if f := faultOf(t.Context(), errors.Join(errors.New("x"), copies.ErrUnsent)); f.Code != "unsent" {
		t.Errorf("%+v", f)
	}
}
