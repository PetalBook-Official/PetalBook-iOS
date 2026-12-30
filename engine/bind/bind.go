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
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"runtime/debug"
	"strings"
	"sync"

	"petalbook.app/core/client/copies"
	"petalbook.app/core/client/phone"
	"petalbook.app/core/client/phone/wire"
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
	// Send has the app make a request of an engine's, a Sending as JSON
	// (transport.go). Stop ends it, More goes on with an answer that was held back.
	Send(request int64, head []byte)
	Stop(request int64)
	More(request int64)
	// Log is a line for the system's log, with nothing of the person's in it.
	Log(isError bool, line string)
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
	// exchanges are the requests that the app makes for the engines.
	exchanges map[int64]*exchange
}

// pages is what an engine does with an account and without one.
type pages interface {
	Handle(context.Context, phone.Request) (*phone.Response, error)
	Pause(context.Context) error
	Resume()
	Close(context.Context) error
}

// engine is an open one. paused is there while it is paused, and closed by the
// end of that. closing says that a Close or a SignOut has begun.
type engine struct {
	pages
	account *phone.Engine // nil for the pages of the device without an account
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
	return &Bind{app: app, engines: map[int64]*engine{}, calls: map[int64]context.CancelFunc{}, bodies: map[int64]io.ReadCloser{}, tokens: map[int64]chan TokenAnswer{}, exchanges: map[int64]*exchange{}}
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
	case errors.Is(err, errLeft):
		f.Code = "left"
	case errors.Is(err, copies.ErrUnsent):
		f.Code = "unsent"
	case errors.Is(err, copies.ErrNoCopy):
		f.Code = "no_copy"
	// Before a full disk, which would pass: only an update of the app helps. Core
	// keeps the error to itself and says the word.
	case wire.FaultOf(ctx, err).Word == "newer":
		f.Code = "newer"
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

// errNoAccount: only the engine of an account can do this.
var errNoAccount = errors.New("these pages have no account")

// ofAccount is with for what only the engine of an account does.
func (b *Bind) ofAccount(call, n int64, work func(ctx context.Context, e *engine) ([]byte, error)) {
	b.with(call, n, func(ctx context.Context, e *engine) ([]byte, error) {
		if e.account == nil {
			return nil, errNoAccount
		}
		return work(ctx, e)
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
	// Writes is phone.Options.Writes, and Metered phone.Options.Metered.
	Writes, Metered bool
}

// Open opens an account (phone.Open) as the engine of this number. The app may
// be told of a change, and be asked for a token, before the call is done.
func (b *Bind) Open(call, n int64, options []byte) {
	b.run(call, func(ctx context.Context) ([]byte, error) {
		var o Options
		if err := json.Unmarshal(options, &o); err != nil {
			return nil, err
		}
		e, err := phone.Open(ctx, phone.Options{Dir: o.Dir, Origin: o.Origin, Person: o.Person, Name: o.Name, Device: o.Device, CacheLimit: o.CacheLimit, Writes: o.Writes, Metered: o.Metered,
			Transport: transport{b}, Logger: slog.New(logger{app: b.app}),
			Host:    host{b, n},
			Client:  copies.Client{Platform: "ios", Version: o.Version, OS: o.OS, Bridge: o.Bridge, Engine: version()},
			Changed: func() { b.app.Changed(n) }})
		if err != nil {
			return nil, err
		}
		b.opened(n, &engine{pages: e, account: e})
		return nil, nil
	})
}

// OpenLocal opens the pages of the device without an account (phone.OpenLocal) as
// the engine of this number. options are a wire.LocalOptions as JSON. Handle, Event,
// Quiet, Resume and Close take it as they do an account's; what asks a server or
// signs out fails, and its State is nil.
func (b *Bind) OpenLocal(call, n int64, options []byte) {
	b.run(call, func(ctx context.Context) ([]byte, error) {
		var o wire.LocalOptions
		if err := json.Unmarshal(options, &o); err != nil {
			return nil, err
		}
		with := o.Phone()
		with.Logger = slog.New(logger{app: b.app})
		l, err := phone.OpenLocal(ctx, with)
		if err != nil {
			return nil, err
		}
		b.opened(n, &engine{pages: l})
		return nil, nil
	})
}

func (b *Bind) opened(n int64, e *engine) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.engines[n] = e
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

// ways are what the person chose for what is not sent.
var ways = map[string]copies.Leaving{"": copies.NotAsked, "send": copies.SendFirst, "export": copies.ExportFirst, "discard": copies.DiscardThem, "everything": copies.Everything}

// errLeft: the account is signed out, and the last of its files go with the next
// Open of any account, or with Forget.
var errLeft = errors.New("not all files of the account are deleted yet")

// SignOut deletes what is kept of the account (phone.SignOut). how is one of
// ways, and exportTo a new folder for "export". After "left" the account is gone
// and its number is no engine's; after any other fault nothing was deleted, and
// the engine goes on. It is not cut short by Cancel.
func (b *Bind) SignOut(call, n int64, how, exportTo string) {
	b.ofAccount(call, n, func(_ context.Context, e *engine) ([]byte, error) {
		way, ok := ways[how]
		if !ok {
			return nil, errors.New("that says nothing about what is not sent")
		}
		e.close(true)
		err := e.account.SignOut(context.Background(), way, exportTo)
		if err != nil && !e.over() {
			e.close(false)
			return nil, err
		}
		b.forget(n)
		if err != nil {
			err = fmt.Errorf("%w: %w", errLeft, err)
		}
		return nil, err
	})
}

// over says whether the engine was closed, whatever closed it.
func (e *engine) over() bool {
	a, err := e.Handle(context.Background(), phone.Request{Method: http.MethodHead, Path: "/device/api/session"})
	if err != nil {
		return errors.Is(err, phone.ErrClosed)
	}
	a.Body.Close()
	return false
}

// Forget is SignOut for an account that is not open.
func (b *Bind) Forget(call int64, dir, origin, person, how, exportTo string) {
	b.run(call, func(context.Context) ([]byte, error) {
		way, ok := ways[how]
		if !ok {
			return nil, errors.New("that says nothing about what is not sent")
		}
		return nil, phone.Forget(context.Background(), dir, origin, person, way, exportTo)
	})
}

// Export writes what is only on this device of a copy to a new folder.
func (b *Bind) Export(call, n int64, id, dir string) {
	b.ofAccount(call, n, func(ctx context.Context, e *engine) ([]byte, error) { return nil, e.account.Export(ctx, id, dir) })
}

// Spaces answers with a list of phone.Offer.
func (b *Bind) Spaces(call, n int64) {
	b.ofAccount(call, n, func(ctx context.Context, e *engine) ([]byte, error) {
		list, err := e.account.Spaces(ctx)
		return encode(list), err
	})
}

// Keep answers with the id of the copy.
func (b *Bind) Keep(call, n int64, space string) {
	b.ofAccount(call, n, func(ctx context.Context, e *engine) ([]byte, error) {
		id, err := e.account.Keep(ctx, space)
		return []byte(id), err
	})
}

func (b *Bind) Drop(call, n int64, id string, sure bool) {
	b.ofAccount(call, n, func(ctx context.Context, e *engine) ([]byte, error) { return nil, e.account.Drop(ctx, id, sure) })
}

func (b *Bind) SyncNow(call, n int64) {
	b.ofAccount(call, n, func(ctx context.Context, e *engine) ([]byte, error) { return nil, e.account.SyncNow(ctx) })
}

// State is the phone.State as JSON, nil of an engine that is not open or has no
// account.
func (b *Bind) State(engine int64) []byte {
	e := b.engine(engine)
	if e == nil || e.account == nil {
		return nil
	}
	s := e.account.State()
	if s.Spaces == nil {
		s.Spaces = []phone.SpaceState{}
	}
	return encode(s)
}

// Metered passes on what the app says of the network (phone.Engine.Metered). It
// comes before the NetworkBack of the same change.
func (b *Bind) Metered(n int64, on bool) {
	if e := b.engine(n); e != nil && e.account != nil {
		e.account.Metered(on)
	}
}

// Event passes on a phone.Event. Without an account only the way to the background
// and back says anything: a pause then holds nothing up, and Quiet writes all that
// was typed to the files.
func (b *Bind) Event(n int64, event int) {
	e := b.engine(n)
	switch {
	case e == nil:
	case phone.Event(event) == phone.InFront:
		e.goOn(func() { // which resumes it
			if e.account == nil {
				e.Resume()
			} else {
				e.account.Event(phone.InFront)
			}
		})
	case phone.Event(event) == phone.InBackground:
		e.pause()
	case e.account != nil:
		e.account.Event(phone.Event(event))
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
	if e.account != nil {
		e.account.Event(phone.InBackground)
	}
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
//
// content is the body of the request as it came, nil for none.
func (b *Bind) Handle(call, n int64, request, content []byte) {
	b.with(call, n, func(ctx context.Context, e *engine) ([]byte, error) {
		var r Request
		if err := json.Unmarshal(request, &r); err != nil {
			return nil, err
		}
		// The body lives longer than the call.
		whole, end := context.WithCancel(context.Background())
		un := context.AfterFunc(ctx, end)
		a, err := e.Handle(whole, phone.Request{Method: r.Method, Path: r.Path, Header: r.Header, Body: content})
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
	return len(b.engines) + len(b.calls) + len(b.bodies) + len(b.tokens) + len(b.exchanges)
}

func encode(v any) []byte {
	out, err := json.Marshal(v)
	if err != nil {
		panic(err) // strings, numbers and lists of them
	}
	return out
}
