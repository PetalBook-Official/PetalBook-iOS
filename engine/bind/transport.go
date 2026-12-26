package bind

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"sync"
)

// The engine's requests to the server go through the app, so that they use the
// system's network: its proxies, its certificates, its rules for mobile data.
// The app asks for the body of a request piece by piece, and gives the answer
// piece by piece.

// Sending is a request of the engine's, as JSON. Length is that of its body, -1
// when it is not known. URL and header hold the person's token: they are for no
// log.
type Sending struct {
	Method, URL string
	Header      map[string]string
	Length      int64
}

// Answered is the begin of an answer, as JSON.
type Answered struct {
	Status int
	Header map[string]string
}

// waits is how much of an answer may wait here before the app is asked to hold
// it back.
const waits = 1 << 20

// exchange is a request that is under way.
type exchange struct {
	began chan struct{} // closed with the first word of an answer, or its failure

	sending sync.Mutex // held while the body is read
	body    io.ReadCloser

	mu     sync.Mutex
	news   sync.Cond
	head   *Answered
	data   []byte
	held   bool  // the app was asked to hold back
	end    error // io.EOF after a whole answer
	closed bool  // nobody reads the answer any more
}

type transport struct{ b *Bind }

func (t transport) RoundTrip(req *http.Request) (*http.Response, error) {
	x := &exchange{began: make(chan struct{}), body: req.Body}
	x.news.L = &x.mu
	head := Sending{Method: req.Method, URL: req.URL.String(), Header: map[string]string{}, Length: req.ContentLength}
	if req.Body == nil || req.Body == http.NoBody {
		head.Length = 0
	} else if head.Length == 0 {
		head.Length = -1
	}
	for name, v := range req.Header {
		head.Header[name] = strings.Join(v, ", ")
	}
	t.b.mu.Lock()
	t.b.last++
	n := t.b.last
	t.b.exchanges[n] = x
	t.b.mu.Unlock()
	t.b.app.Send(n, encode(head))
	ctx := req.Context()
	select {
	case <-x.began:
	case <-ctx.Done():
		t.b.drop(n, x)
		return nil, context.Cause(ctx)
	}
	x.mu.Lock()
	got, err := x.head, x.end
	x.mu.Unlock()
	if got == nil {
		t.b.drop(n, x)
		return nil, err
	}
	out := &http.Response{StatusCode: got.Status, Status: http.StatusText(got.Status), Proto: "HTTP/1.1", ProtoMajor: 1, ProtoMinor: 1, Header: http.Header{}, ContentLength: -1, Request: req}
	for name, v := range got.Header {
		out.Header.Set(name, v)
	}
	un := context.AfterFunc(ctx, func() { x.finish(context.Cause(ctx)); t.b.drop(n, x) })
	out.Body = &incoming{b: t.b, n: n, x: x, un: un}
	return out, nil
}

// noBody closes the body of a request: at the end of the exchange, not with the
// first word of an answer. A server may answer before it has read all of a
// body, and the app goes on sending until its request ends; a body that broke
// off there would take the answer along.
func (x *exchange) noBody() {
	x.sending.Lock()
	defer x.sending.Unlock()
	if x.body != nil {
		x.body.Close()
		x.body = nil
	}
}

func (x *exchange) finish(err error) {
	x.mu.Lock()
	defer x.mu.Unlock()
	if x.end != nil {
		return
	}
	x.end = err
	if x.head == nil {
		close(x.began)
	}
	x.news.Broadcast()
}

// drop forgets an exchange, and has the app end it when it goes on.
func (b *Bind) drop(n int64, x *exchange) {
	b.mu.Lock()
	_, is := b.exchanges[n]
	delete(b.exchanges, n)
	b.mu.Unlock()
	x.mu.Lock()
	goesOn := x.end == nil || !errors.Is(x.end, io.EOF)
	x.closed, x.data = true, nil
	x.mu.Unlock()
	x.noBody()
	if is && goesOn {
		b.app.Stop(n)
	}
}

func (b *Bind) exchange(n int64) *exchange {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.exchanges[n]
}

// SendMore reads the next bytes of the body of a request into p: how many, 0 at
// its end, and -1 when there is no more of it to be had, so that what was sent is
// not a whole one.
func (b *Bind) SendMore(n int64, p []byte) int {
	x := b.exchange(n)
	if x == nil {
		return -1
	}
	x.sending.Lock()
	defer x.sending.Unlock()
	if x.body == nil {
		return -1
	}
	got, err := io.ReadAtLeast(x.body, p, 1)
	switch {
	case got > 0:
		return got
	case errors.Is(err, io.EOF):
		return 0
	}
	return -1
}

// Answer is the begin of an answer.
func (b *Bind) Answer(n int64, head []byte) {
	x := b.exchange(n)
	if x == nil {
		return
	}
	var a Answered
	if err := json.Unmarshal(head, &a); err != nil {
		x.finish(errors.New("an answer that cannot be read"))
		return
	}
	x.mu.Lock()
	defer x.mu.Unlock()
	if x.head == nil && x.end == nil {
		x.head = &a
		close(x.began)
	}
}

// Data is more of an answer, which is only lent. With false the app holds the
// rest back until App.More.
func (b *Bind) Data(n int64, p []byte) bool {
	x := b.exchange(n)
	if x == nil {
		return true
	}
	x.mu.Lock()
	defer x.mu.Unlock()
	if x.closed || x.end != nil {
		return true
	}
	x.data = append(x.data, p...)
	// Held until Read says More: the app stopped at the first false, and a
	// later true would leave it stopped for good.
	if len(x.data) >= waits {
		x.held = true
	}
	x.news.Broadcast()
	return !x.held
}

// End is the end of an exchange: "" after a whole answer, or why there is none.
func (b *Bind) End(n int64, why string) {
	x := b.exchange(n)
	switch {
	case x == nil:
		return
	case why == "":
		x.finish(io.EOF)
	default:
		x.finish(errors.New(why))
	}
	// Not here: a read of the body may wait for the disk.
	go x.noBody()
}

// incoming is the body of an answer.
type incoming struct {
	b  *Bind
	n  int64
	x  *exchange
	un func() bool
}

func (r *incoming) Read(p []byte) (int, error) {
	x := r.x
	x.mu.Lock()
	for len(x.data) == 0 && x.end == nil && !x.closed && len(p) > 0 {
		x.news.Wait()
	}
	if len(x.data) == 0 {
		defer x.mu.Unlock()
		switch {
		case x.end != nil:
			return 0, x.end
		case x.closed:
			return 0, http.ErrBodyReadAfterClose
		}
		return 0, nil
	}
	got := copy(p, x.data)
	x.data = x.data[got:]
	goOn := x.held && len(x.data) < waits/2
	if goOn {
		x.held = false
	}
	x.mu.Unlock()
	if goOn {
		r.b.app.More(r.n)
	}
	return got, nil
}

func (r *incoming) Close() error {
	r.un()
	r.b.drop(r.n, r.x)
	r.x.mu.Lock()
	r.x.news.Broadcast()
	r.x.mu.Unlock()
	return nil
}
