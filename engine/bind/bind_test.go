package bind

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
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
	sends   map[int64]func() // ends a request that the app makes
	more    map[int64]chan struct{}
	holds   atomic.Int64
	log     []string
}

func newShell(t *testing.T) *shell {
	s := &shell{t: t, waiting: map[int64]chan result{}, token: `{}`, sends: map[int64]func(){}, more: map[int64]chan struct{}{}}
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

// sending is the body of a request, as the app gets it.
type sending struct {
	b *Bind
	n int64
}

func (r sending) Read(p []byte) (int, error) {
	switch n := r.b.SendMore(r.n, p); n {
	case 0:
		return 0, io.EOF
	case -1:
		return 0, io.ErrUnexpectedEOF
	default:
		return n, nil
	}
}

// Send makes the request as the app does with the system's network.
func (s *shell) Send(n int64, head []byte) {
	var h Sending
	if err := json.Unmarshal(head, &h); err != nil {
		s.t.Error(err)
	}
	ctx, end := context.WithCancel(context.Background())
	more := make(chan struct{}, 1)
	s.mu.Lock()
	s.sends[n], s.more[n] = end, more
	s.mu.Unlock()
	go func() {
		defer end()
		var body io.Reader
		if h.Length != 0 {
			body = sending{s.b, n}
		}
		req, err := http.NewRequestWithContext(ctx, h.Method, h.URL, body)
		if err != nil {
			s.b.End(n, err.Error())
			return
		}
		req.ContentLength = h.Length
		for name, v := range h.Header {
			req.Header.Set(name, v)
		}
		resp, err := http.DefaultTransport.RoundTrip(req)
		if err != nil {
			s.b.End(n, "no connection")
			return
		}
		defer resp.Body.Close()
		a := Answered{Status: resp.StatusCode, Header: map[string]string{}}
		for name, v := range resp.Header {
			a.Header[name] = strings.Join(v, ", ")
		}
		s.b.Answer(n, encode(a))
		part := make([]byte, 64<<10)
		for {
			got, err := resp.Body.Read(part)
			if got > 0 && !s.b.Data(n, part[:got]) {
				s.holds.Add(1)
				select {
				case <-more:
				case <-ctx.Done():
				}
			}
			if errors.Is(err, io.EOF) {
				s.b.End(n, "")
				return
			} else if err != nil {
				s.b.End(n, "broken off")
				return
			}
		}
	}()
}

func (s *shell) Stop(n int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.sends[n]()
}

func (s *shell) More(n int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.more[n] <- struct{}{}
}

func (s *shell) Log(_ bool, line string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.log = append(s.log, line)
}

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
	if err := json.Unmarshal([]byte(s.do("", func(c int64) { s.b.Handle(c, n, req, nil) })), &r); err != nil {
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
	return encode(Options{Dir: dir, Origin: origin, Person: person, Name: person, Device: "phone", Version: "0.1.0", OS: "26.1", Bridge: 1, Writes: true})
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

	s.do("", func(c int64) { s.b.SignOut(c, 1, "", "") })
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
		if (e.paused != nil) != (e.account.State().Reason == phone.ReasonPaused) {
			t.Fatalf("%v, but %q", e.paused != nil, e.account.State().Reason)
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
		if err := json.Unmarshal([]byte(s.do("", func(c int64) { s.b.Handle(c, 1, page, nil) })), &r); err != nil {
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

func (s *shell) write(n int64, method, path string, body []byte) (int, string) {
	s.t.Helper()
	req := encode(Request{Method: method, Path: path, Header: map[string]string{"Content-Type": "application/json"}})
	var r Response
	if err := json.Unmarshal([]byte(s.do("", func(c int64) { s.b.Handle(c, n, req, body) })), &r); err != nil {
		s.t.Fatal(err)
	}
	defer s.b.CloseBody(r.Body)
	return r.Status, s.do("", func(c int64) { s.b.Read(c, r.Body, 4000) })
}

func unsent(n int) func(phone.State) bool {
	return func(st phone.State) bool { return len(st.Spaces) == 1 && st.Spaces[0].Unsent == n }
}

func files(t *testing.T, dir string) (n int, all string) {
	t.Helper()
	if err := filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		b, err := os.ReadFile(p)
		n, all = n+1, all+string(b)
		return err
	}); err != nil {
		t.Fatal(err)
	}
	return n, all
}

// What is written stays without a network, and each way out does what it says.
func TestWrittenWithoutANetworkAndTheWaysOut(t *testing.T) {
	srv, sp, tok := server(t)
	s, dir := newShell(t), t.TempDir()
	s.says(`{"token":"` + tok + `"}`)
	s.do("", func(c int64) { s.b.Open(c, 1, options(dir, srv.URL, "bo")) })
	id := s.do("", func(c int64) { s.b.Keep(c, 1, sp.ID) })
	s.until(1, "kept", kept)
	srv.CloseClientConnections()
	srv.Close()

	// The bytes as they are, text of any kind among them.
	text := "Marigold \u2028 \U0001F33C " + strings.Repeat("grows. ", 100_000)
	body, _ := json.Marshal(map[string]any{"meta": map[string]any{"title": "Two"}, "body": text})
	if status, said := s.write(1, "POST", "/device/api/spaces/"+id+"/pages", body); status/100 != 2 {
		t.Fatalf("%d %s", status, said)
	}
	// Half a body is no page.
	if status, _ := s.write(1, "POST", "/device/api/spaces/"+id+"/pages", body[:len(body)/2]); status != 400 {
		t.Errorf("half a body: %d", status)
	}
	s.until(1, "unsent", unsent(1))
	s.do("unsent", func(c int64) { s.b.Drop(c, 1, id, false) })

	out := filepath.Join(t.TempDir(), "out")
	s.do("", func(c int64) { s.b.Export(c, 1, id, out) })
	if n, all := files(t, out); n != 1 || !strings.Contains(all, "Marigold") {
		t.Errorf("%d files", n)
	}
	s.until(1, "unsent still", unsent(1))

	s.do("unsent", func(c int64) { s.b.SignOut(c, 1, "", "") })
	s.do("failed", func(c int64) { s.b.SignOut(c, 1, "keep", "") })
	_, to := s.begin(func(c int64) { s.b.SignOut(c, 1, "send", "") })
	if r := s.wait(to); r.fault == nil || r.fault.Code != "offline" {
		t.Errorf("%+v", r.fault)
	}
	// A folder that cannot be had: nothing is deleted.
	s.do("failed", func(c int64) { s.b.SignOut(c, 1, "export", filepath.Join(dir, "within")) })
	s.until(1, "there still", unsent(1))
	s.do("", func(c int64) { s.b.Close(c, 1) })
	s.do("unsent", func(c int64) { s.b.Forget(c, dir, srv.URL, "bo", "", "") })
	// Who has it all deleted is compared as always while it can be looked at.
	s.do("unsent", func(c int64) { s.b.Forget(c, dir, srv.URL, "bo", "everything", "") })
	s.do("", func(c int64) { s.b.Open(c, 2, options(dir, srv.URL, "bo")) })
	out = filepath.Join(t.TempDir(), "out")
	s.do("", func(c int64) { s.b.SignOut(c, 2, "export", out) })
	if n, all := files(t, out); n != 1 || !strings.Contains(all, "Marigold") {
		t.Errorf("%d files", n)
	}
	if left, err := os.ReadDir(dir); err != nil || len(left) != 0 {
		t.Errorf("%v %v", left, err)
	}
	s.do("closed", func(c int64) { s.b.SignOut(c, 2, "discard", "") })
}

// What the app carries arrives whole both ways, held back where it is read slowly.
func TestRequestsOfTheApp(t *testing.T) {
	big := bytes.Repeat([]byte("0123456789abcdef"), 1<<18) // 4 MiB
	gate := make(chan struct{})
	defer close(gate)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/back":
			got, err := io.ReadAll(r.Body)
			w.Header().Set("Was", fmt.Sprint(r.ContentLength, err, r.Header.Get("Authorization")))
			w.Write(got)
		case "/half":
			w.Header().Set("Content-Length", "100")
			w.Write([]byte("half"))
		case "/silent":
			select {
			case <-gate:
			case <-r.Context().Done():
			}
		}
	}))
	defer srv.Close()
	s := newShell(t)
	c := http.Client{Transport: transport{s.b}}
	req, _ := http.NewRequest("POST", srv.URL+"/back", io.NopCloser(bytes.NewReader(big)))
	req.ContentLength = int64(len(big))
	req.Header.Set("Authorization", "Bearer x")
	resp, err := c.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	time.Sleep(100 * time.Millisecond) // nobody reads yet
	got, err := io.ReadAll(resp.Body)
	resp.Body.Close()
	if err != nil || !bytes.Equal(got, big) || resp.Header.Get("Was") != fmt.Sprint(len(big), nil, "Bearer x") {
		t.Errorf("%d bytes, %v, %q", len(got), err, resp.Header.Get("Was"))
	}
	if s.holds.Load() == 0 {
		t.Error("nothing was held back")
	}
	// Broken off in the middle.
	resp, err = c.Get(srv.URL + "/half")
	if err != nil {
		t.Fatal(err)
	}
	if got, err := io.ReadAll(resp.Body); err == nil {
		t.Errorf("%q is taken for a whole answer", got)
	}
	resp.Body.Close()
	// Left unread, and given up.
	if resp, err = c.Post(srv.URL+"/back", "text/plain", bytes.NewReader(big)); err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	ctx, end := context.WithTimeout(t.Context(), 50*time.Millisecond)
	defer end()
	req, _ = http.NewRequestWithContext(ctx, "GET", srv.URL+"/silent", nil)
	if _, err := c.Do(req); !errors.Is(err, context.DeadlineExceeded) {
		t.Errorf("%v", err)
	}
	srv.CloseClientConnections()
	if _, err := c.Get("http://127.0.0.1:1/"); err == nil {
		t.Error("an answer of nobody")
	}
}

func TestTheLogHasNothingOfThePersons(t *testing.T) {
	s := newShell(t)
	l := slog.New(logger{app: s}).With("space", "01JD3K8Q7Z")
	l.Info("quiet")
	l.Warn("a file could not be written", "path", "Secret plans.md", "title", "Secret", "reason", "Secret plans", "error",
		fmt.Errorf("writing: %w", &fs.PathError{Op: "open", Path: "/x/Secret plans.md", Err: syscall.ENOSPC}))
	l.Error("refused", "error", &copies.Refusal{Status: 403, Code: "feature_off", Msg: "Secret"})
	l.Error("odd", "error", fmt.Errorf("about Secret: %w", errors.New("Secret")))
	want := []string{"a file could not be written space=01JD3K8Q7Z error=no_space_left_on_device", "refused space=01JD3K8Q7Z error=refused/feature_off", "odd space=01JD3K8Q7Z error=*errors.errorString"}
	if !slices.Equal(s.log, want) {
		t.Errorf("%q", s.log)
	}
}

// quiet is an app that only notes what it is asked.
type quiet struct {
	sent  chan int64
	mores atomic.Int64
	stops atomic.Int64
}

func (*quiet) Done(int64, []byte, []byte) {}
func (*quiet) Token(int64, int64, bool)   {}
func (*quiet) Changed(int64)              {}
func (q *quiet) Send(n int64, _ []byte)   { q.sent <- n }
func (q *quiet) Stop(int64)               { q.stops.Add(1) }
func (q *quiet) More(int64)               { q.mores.Add(1) }
func (*quiet) Log(bool, string)           {}

type closing struct {
	io.Reader
	closed atomic.Bool
}

func (c *closing) Close() error { c.closed.Store(true); return nil }

func asked(t *testing.T, method string, body io.ReadCloser, length int64) (*Bind, *quiet, int64, chan *http.Response) {
	t.Helper()
	q := &quiet{sent: make(chan int64, 1)}
	b := New(q)
	req, err := http.NewRequest(method, "http://server.test/x", nil)
	if err != nil {
		t.Fatal(err)
	}
	if body != nil {
		req.Body, req.ContentLength = body, length
	}
	got := make(chan *http.Response, 1)
	go func() {
		resp, err := transport{b}.RoundTrip(req)
		if err != nil {
			t.Error(err)
		}
		got <- resp
	}()
	return b, q, <-q.sent, got
}

// An answer that was held back stays so until it is read: the app stopped at the
// first false, and nothing but More starts it again.
func TestHeldUntilRead(t *testing.T) {
	b, q, n, got := asked(t, "GET", nil, 0)
	b.Answer(n, encode(Answered{Status: 200}))
	resp := <-got
	if !b.Data(n, make([]byte, waits-10<<10)) {
		t.Fatal("held back too early")
	}
	if b.Data(n, make([]byte, 16<<10)) {
		t.Fatal("not held back")
	}
	// Some of it is read, not half.
	if _, err := io.ReadFull(resp.Body, make([]byte, 32<<10)); err != nil {
		t.Fatal(err)
	}
	if b.Data(n, make([]byte, 16<<10)) {
		t.Error("goes on by itself: the app is not told to")
	}
	if q.mores.Load() != 0 {
		t.Error("More too early")
	}
	if _, err := io.ReadFull(resp.Body, make([]byte, waits/2+64<<10)); err != nil {
		t.Fatal(err)
	}
	if q.mores.Load() != 1 {
		t.Errorf("More %d times", q.mores.Load())
	}
	if !b.Data(n, []byte("end")) {
		t.Error("held back after More")
	}
	b.End(n, "")
	rest, err := io.ReadAll(resp.Body)
	if err != nil || !bytes.HasSuffix(rest, []byte("end")) {
		t.Error(len(rest), err)
	}
	resp.Body.Close()
	if q.mores.Load() != 1 || q.stops.Load() != 0 {
		t.Error(q.mores.Load(), q.stops.Load())
	}
}

// A server may answer before it has read a body. The body goes on until the
// request ends, and the answer can be read.
func TestAnsweredBeforeTheBodyIsSent(t *testing.T) {
	body := &closing{Reader: bytes.NewReader(make([]byte, 3<<20))}
	b, q, n, got := asked(t, "PUT", body, 3<<20)
	part := make([]byte, 64<<10)
	if b.SendMore(n, part) <= 0 {
		t.Fatal("no body")
	}
	b.Answer(n, encode(Answered{Status: 413}))
	resp := <-got
	if resp.StatusCode != 413 {
		t.Fatal(resp.StatusCode)
	}
	if got := b.SendMore(n, part); got <= 0 {
		t.Fatalf("the body broke off with the answer: %d", got)
	}
	if body.closed.Load() {
		t.Error("closed while it is sent")
	}
	b.Data(n, []byte(`{"code":"too_large"}`))
	b.End(n, "")
	text, err := io.ReadAll(resp.Body)
	if err != nil || string(text) != `{"code":"too_large"}` {
		t.Error(string(text), err)
	}
	resp.Body.Close()
	for end := time.Now().Add(5 * time.Second); !body.closed.Load() && time.Now().Before(end); time.Sleep(time.Millisecond) {
	}
	if !body.closed.Load() {
		t.Error("the body is never closed")
	}
	if b.SendMore(n, part) != -1 || q.stops.Load() != 0 {
		t.Error("goes on after its end", q.stops.Load())
	}
}

// A request that is given up closes its body too.
func TestGivenUpClosesTheBody(t *testing.T) {
	body := &closing{Reader: bytes.NewReader(make([]byte, 1<<20))}
	q := &quiet{sent: make(chan int64, 1)}
	b := New(q)
	ctx, stop := context.WithCancel(context.Background())
	req, _ := http.NewRequestWithContext(ctx, "PUT", "http://server.test/x", body)
	failed := make(chan error, 1)
	go func() {
		_, err := transport{b}.RoundTrip(req)
		failed <- err
	}()
	<-q.sent
	stop()
	if err := <-failed; !errors.Is(err, context.Canceled) {
		t.Error(err)
	}
	if !body.closed.Load() || q.stops.Load() != 1 {
		t.Error(body.closed.Load(), q.stops.Load())
	}
}
