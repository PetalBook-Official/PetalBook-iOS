// Package bind is Core's engine for a phone (petalbook.app/core/client/phone) as
// something that a C library can offer: every engine, call and answer is a whole
// number, and all else are strings and bytes. It decides nothing itself.
//
// No panic is caught here. One in the middle of a write ends the app, and the
// next start goes on from what is on the disk; what only reads is caught by
// phone.Handle.
package bind

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"runtime/debug"
	"strings"
	"sync"

	"petalbook.app/core/client/copies"
	"petalbook.app/core/client/phone"
)

// App is the app's side. Its methods are called from any thread, and return
// soon.
type App interface {
	// Done ends a call, once for each. fault is nil, or a Fault as JSON. The
	// bytes are only lent.
	Done(call int64, fault, answer []byte)
	// Token asks for a token of an engine's person. Bind.Token answers.
	Token(engine, request int64, fresh bool)
	// Changed says that the State of an engine is another now.
	Changed(engine int64)
}

// Bind has the engines that are open, the calls that are not done, and the
// bodies that are not closed. The app chooses the numbers of engines and calls,
// each once.
type Bind struct {
	app App

	mu      sync.Mutex
	last    int64 // the last number of a body or of a request for a token
	engines map[int64]*engine
	calls   map[int64]context.CancelFunc
	bodies  map[int64]io.ReadCloser
	tokens  map[int64]chan TokenAnswer
}

// engine is an open one. paused is there while it is paused, and closed by the
// end of that. closing says that a Close or a SignOut has begun.
type engine struct {
	*phone.Engine
	mu      sync.Mutex
	paused  chan struct{}
	closing bool
}

func (e *engine) close(on bool) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.closing = on
}

// cutOff is err, or ErrClosed for what ended because the app closes the engine:
// Core says of it that the server cannot be reached, or that it is paused.
func (e *engine) cutOff(ctx context.Context, err error) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closing && ctx.Err() == nil && (errors.As(err, new(*copies.Unavailable)) || errors.Is(err, copies.ErrPaused) || errors.Is(err, context.Canceled)) {
		return phone.ErrClosed
	}
	return err
}

func New(app App) *Bind {
	return &Bind{app: app, engines: map[int64]*engine{}, calls: map[int64]context.CancelFunc{}, bodies: map[int64]io.ReadCloser{}, tokens: map[int64]chan TokenAnswer{}}
}

// Fault is an error as the app gets it. Message is for a log, never for a
// person: it may name files and addresses.
type Fault struct {
	Code    string `json:"code"`
	Message string `json:"message"`
	// Server is the server's own code, of "refused" and "ended".
	Server string `json:"server,omitempty"`
}

func faultOf(ctx context.Context, err error) Fault {
	f := Fault{Code: "failed", Message: err.Error()}
	var ended *copies.Ended
	var refused *copies.Refusal
	switch {
	case errors.Is(err, phone.ErrNotNow):
		f.Code = "not_now"
	case errors.Is(err, phone.ErrOtherPerson):
		f.Code = "other_person"
	case errors.Is(err, phone.ErrOpen):
		f.Code = "open"
	case errors.Is(err, phone.ErrClosed), errors.Is(err, copies.ErrClosed):
		f.Code = "closed"
	case errors.Is(err, copies.ErrPaused):
		f.Code = "paused"
	case errors.Is(err, copies.ErrUnsent):
		f.Code = "unsent"
	case errors.Is(err, copies.ErrNoCopy):
		f.Code = "no_copy"
	case errors.Is(err, copies.ErrDiskFull):
		f.Code = "disk_full"
	case errors.As(err, &ended):
		f.Code, f.Server = "ended", ended.Code
	case ctx.Err() != nil, errors.Is(err, errResumed):
		f.Code = "cancelled"
	case errors.As(err, &refused):
		f.Code, f.Server = "refused", refused.Code
	case errors.As(err, new(*copies.Unavailable)):
		f.Code = "offline"
	case errors.Is(err, context.Canceled), errors.Is(err, io.ErrClosedPipe):
		f.Code = "closed" // the engine, or the body, under a call that goes on
	}
	return f
}

// run does the work of a call beside the app's thread. Cancel ends its context.
func (b *Bind) run(call int64, work func(ctx context.Context) ([]byte, error)) {
	ctx, cancel := context.WithCancel(context.Background())
	b.mu.Lock()
	b.calls[call] = cancel
	b.mu.Unlock()
	go func() {
		answer, err := work(ctx)
		var fault []byte
		if err != nil {
			fault, answer = encode(faultOf(ctx, err)), nil
		}
		b.mu.Lock()
		delete(b.calls, call)
		b.mu.Unlock()
		cancel()
		b.app.Done(call, fault, answer)
	}()
}

// with is run for a call to an engine that is open.
func (b *Bind) with(call, n int64, work func(ctx context.Context, e *engine) ([]byte, error)) {
	e := b.engine(n)
	b.run(call, func(ctx context.Context) ([]byte, error) {
		if e == nil {
			return nil, phone.ErrClosed
		}
		answer, err := work(ctx, e)
		if err != nil {
			err = e.cutOff(ctx, err)
		}
		return answer, err
	})
}

func (b *Bind) engine(n int64) *engine {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.engines[n]
}

// Cancel ends a call early. It is still answered; one that is done, or not
// begun, is none.
func (b *Bind) Cancel(call int64) {
	b.mu.Lock()
	cancel := b.calls[call]
	b.mu.Unlock()
	if cancel != nil {
		cancel()
	}
}

// Options are the options of Open, as JSON.
type Options struct {
	Dir, Origin, Person, Name, Device string
	Version, OS                       string // of the app and of the system
	Bridge                            int
	CacheLimit                        int64
}

// Open opens an account (phone.Open) as the engine of this number. The app may
// be told of a change, and be asked for a token, before the call is done.
func (b *Bind) Open(call, n int64, options []byte) {
	b.run(call, func(ctx context.Context) ([]byte, error) {
		var o Options
		if err := json.Unmarshal(options, &o); err != nil {
			return nil, err
		}
		e, err := phone.Open(ctx, phone.Options{Dir: o.Dir, Origin: o.Origin, Person: o.Person, Name: o.Name, Device: o.Device, CacheLimit: o.CacheLimit,
			Host:    host{b, n},
			Client:  copies.Client{Platform: "ios", Version: o.Version, OS: o.OS, Bridge: o.Bridge, Engine: version()},
			Changed: func() { b.app.Changed(n) }})
		if err != nil {
			return nil, err
		}
		b.mu.Lock()
		b.engines[n] = &engine{Engine: e}
		b.mu.Unlock()
		return nil, nil
	})
}

// version is Core's: the commit, for a Core that is no release.
func version() string {
	info, ok := debug.ReadBuildInfo()
	if !ok {
		return ""
	}
	for _, m := range info.Deps {
		if m.Path != "petalbook.app/core" {
			continue
		}
		if m.Replace != nil {
			m = m.Replace
		}
		if parts := strings.Split(m.Version, "-"); len(parts) > 2 {
			return parts[len(parts)-1]
		}
		return strings.TrimPrefix(m.Version, "v")
	}
	return ""
}

// host is the app as an engine asks it.
type host struct {
	b      *Bind
	engine int64
}

// TokenAnswer is what the app says when it is asked for a token, as JSON: the
// token, or NotNow, or Ended. None of them is no token now.
type TokenAnswer struct {
	Token  string
	NotNow bool
	Ended  *struct {
		Code, Message, Copies string
		Remove                []string
	}
}

func (h host) Token(ctx context.Context, fresh bool) (string, error) {
	answer := make(chan TokenAnswer, 1)
	h.b.mu.Lock()
	h.b.last++
	request := h.b.last
	h.b.tokens[request] = answer
	h.b.mu.Unlock()
	defer func() {
		h.b.mu.Lock()
		delete(h.b.tokens, request)
		h.b.mu.Unlock()
	}()
	h.b.app.Token(h.engine, request, fresh)
	select {
	case a := <-answer:
		switch {
		case a.Ended != nil:
			return "", &phone.Ended{Code: a.Ended.Code, Msg: a.Ended.Message, Copies: a.Ended.Copies, Remove: a.Ended.Remove}
		case a.NotNow:
			return "", phone.ErrNotNow
		case a.Token == "":
			return "", errors.New("the app has no token now")
		}
		return a.Token, nil
	case <-ctx.Done():
		return "", ctx.Err()
	}
}

// Token answers a request of App.Token. An answer that nobody waits for any more
// is dropped.
func (b *Bind) Token(request int64, answer []byte) {
	var a TokenAnswer
	if json.Unmarshal(answer, &a) != nil {
		a = TokenAnswer{}
	}
	b.mu.Lock()
	wants := b.tokens[request]
	delete(b.tokens, request)
	b.mu.Unlock()
	if wants != nil {
		wants <- a
	}
}

// Close closes an engine, whose number is no engine's afterwards. It is not cut
// short by Cancel.
func (b *Bind) Close(call, n int64) {
	b.with(call, n, func(_ context.Context, e *engine) ([]byte, error) {
		defer b.forget(n)
		e.close(true)
		return nil, e.Close(context.Background())
	})
}

func (b *Bind) forget(engine int64) {
	b.mu.Lock()
	defer b.mu.Unlock()
	delete(b.engines, engine)
}

// SignOut deletes what is kept of the account. After an error the engine may
// still be open, or not; Close is right in both cases. It is not cut short by
// Cancel.
func (b *Bind) SignOut(call, n int64) {
	b.with(call, n, func(_ context.Context, e *engine) ([]byte, error) {
		e.close(true)
		err := e.SignOut(context.Background())
		if err == nil {
			b.forget(n)
		} else {
			e.close(false) // it may be open still; when it is not, Core says so
		}
		return nil, err
	})
}

// Forget is SignOut for an account that is not open.
func (b *Bind) Forget(call int64, dir, origin, person string) {
	b.run(call, func(context.Context) ([]byte, error) { return nil, phone.Forget(dir, origin, person) })
}

// Spaces answers with a list of phone.Offer.
func (b *Bind) Spaces(call, n int64) {
	b.with(call, n, func(ctx context.Context, e *engine) ([]byte, error) {
		list, err := e.Spaces(ctx)
		return encode(list), err
	})
}

// Keep answers with the id of the copy.
func (b *Bind) Keep(call, n int64, space string) {
	b.with(call, n, func(ctx context.Context, e *engine) ([]byte, error) {
		id, err := e.Keep(ctx, space)
		return []byte(id), err
	})
}

func (b *Bind) Drop(call, n int64, id string, sure bool) {
	b.with(call, n, func(ctx context.Context, e *engine) ([]byte, error) { return nil, e.Drop(ctx, id, sure) })
}

func (b *Bind) SyncNow(call, n int64) {
	b.with(call, n, func(ctx context.Context, e *engine) ([]byte, error) { return nil, e.SyncNow(ctx) })
}

// State is the phone.State as JSON, nil of an engine that is not open.
func (b *Bind) State(engine int64) []byte {
	e := b.engine(engine)
	if e == nil {
		return nil
	}
	s := e.State()
	if s.Spaces == nil {
		s.Spaces = []phone.SpaceState{}
	}
	return encode(s)
}

// Event passes on a phone.Event.
func (b *Bind) Event(n int64, event int) {
	e := b.engine(n)
	switch {
	case e == nil:
	case phone.Event(event) == phone.InFront:
		e.goOn(func() { e.Event(phone.InFront) }) // which resumes it
	case phone.Event(event) == phone.InBackground:
		e.pause()
	default:
		e.Event(phone.Event(event))
	}
}

// Quiet is done when all work has ended after InBackground. A Resume ends it as
// one that was cancelled, also when it came before: a wait never pauses an
// engine that goes on.
func (b *Bind) Quiet(call, n int64) {
	b.with(call, n, func(ctx context.Context, e *engine) ([]byte, error) {
		e.mu.Lock()
		resumed := e.paused
		e.mu.Unlock()
		if resumed == nil {
			return nil, errResumed
		}
		wait, end := context.WithCancel(ctx)
		defer end()
		go func() {
			select {
			case <-resumed:
				end()
			case <-wait.Done():
			}
		}()
		err := e.Pause(wait)
		e.mu.Lock()
		defer e.mu.Unlock()
		if e.paused == nil {
			e.Resume() // that Pause may have come after a Resume
		}
		if e.paused != resumed { // nil, or a later pause
			return nil, errResumed
		}
		return nil, err
	})
}

var errResumed = errors.New("the engine goes on already")

func (e *engine) pause() {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.paused == nil {
		e.paused = make(chan struct{})
	}
	e.Event(phone.InBackground)
}

func (b *Bind) Resume(n int64) {
	if e := b.engine(n); e != nil {
		e.goOn(e.Resume)
	}
}

// goOn ends a pause. All of it is in one hold of mu, as is a pause: the last of
// them counts.
func (e *engine) goOn(resume func()) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.paused != nil {
		close(e.paused)
		e.paused = nil
	}
	resume()
}

// Request is a phone.Request, as JSON.
type Request struct {
	Method, Path string
	Header       map[string]string
}

// Response is the answer to one. Body is the number of its body, which the app
// closes.
type Response struct {
	Status int
	Header map[string]string
	Body   int64
}

// Handle answers a request of the web app. Cancel is for the time until the call
// is done; from then on CloseBody ends it.
func (b *Bind) Handle(call, n int64, request []byte) {
	b.with(call, n, func(ctx context.Context, e *engine) ([]byte, error) {
		var r Request
		if err := json.Unmarshal(request, &r); err != nil {
			return nil, err
		}
		// The body lives longer than the call.
		whole, end := context.WithCancel(context.Background())
		un := context.AfterFunc(ctx, end)
		a, err := e.Handle(whole, phone.Request{Method: r.Method, Path: r.Path, Header: r.Header})
		un()
		if err != nil {
			end()
			return nil, err
		}
		b.mu.Lock()
		b.last++
		n := b.last
		b.bodies[n] = body{a.Body, end}
		b.mu.Unlock()
		return encode(Response{Status: a.Status, Header: a.Header, Body: n}), nil
	})
}

type body struct {
	io.ReadCloser
	end context.CancelFunc
}

func (b body) Close() error {
	b.end()
	return b.ReadCloser.Close()
}

// chunk is the most that one Read answers with.
const chunk = 256 << 10

// Read answers with the next bytes of a body, at most so many, and with none at
// its end. Cancel ends the body too.
func (b *Bind) Read(call, n int64, most int) {
	b.mu.Lock()
	from := b.bodies[n]
	b.mu.Unlock()
	b.run(call, func(ctx context.Context) ([]byte, error) {
		if from == nil {
			return nil, phone.ErrClosed
		}
		defer context.AfterFunc(ctx, func() { b.CloseBody(n) })()
		into := make([]byte, min(max(most, 1), chunk))
		got, err := io.ReadAtLeast(from, into, 1)
		if errors.Is(err, io.EOF) {
			err = nil
		}
		return into[:got], err
	})
}

// CloseBody closes a body, read to its end or not.
func (b *Bind) CloseBody(n int64) {
	b.mu.Lock()
	it := b.bodies[n]
	delete(b.bodies, n)
	b.mu.Unlock()
	if it != nil {
		it.Close()
	}
}

// Held is how many engines, calls, bodies and requests for a token there are:
// what a test looks at.
func (b *Bind) Held() int {
	b.mu.Lock()
	defer b.mu.Unlock()
	return len(b.engines) + len(b.calls) + len(b.bodies) + len(b.tokens)
}

func encode(v any) []byte {
	out, err := json.Marshal(v)
	if err != nil {
		panic(err) // strings, numbers and lists of them
	}
	return out
}
