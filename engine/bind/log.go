package bind

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"regexp"
	"slices"
	"strings"
	"syscall"
)

// logger gives the app's log warnings and errors, and nothing of what the person
// wrote or named: Core's messages are fixed sentences, and what comes with them
// may hold paths, titles and addresses. So only words and ids of a few names pass,
// and of an error what kind it is.
type logger struct {
	app  App
	with []slog.Attr
}

var plain = regexp.MustCompile(`^[A-Za-z0-9_.-]{1,40}$`)

func (logger) Enabled(_ context.Context, l slog.Level) bool { return l >= slog.LevelWarn }

func (h logger) Handle(_ context.Context, r slog.Record) error {
	out := []string{r.Message}
	add := func(a slog.Attr) bool {
		v := a.Value.Resolve()
		switch a.Key {
		case "space", "account", "reason", "state", "change", "outcome":
			if s := v.String(); plain.MatchString(s) {
				out = append(out, a.Key+"="+s)
			}
		case "error", "err":
			if err, ok := v.Any().(error); ok {
				out = append(out, "error="+kind(err))
			}
		}
		return true
	}
	for _, a := range h.with {
		add(a)
	}
	r.Attrs(add)
	h.app.Log(r.Level >= slog.LevelError, strings.Join(out, " "))
	return nil
}

func (h logger) WithAttrs(a []slog.Attr) slog.Handler {
	h.with = append(h.with[:len(h.with):len(h.with)], a...)
	return h
}
func (h logger) WithGroup(string) slog.Handler { return h }

// kind is what an error is, without its words. Of several it says each once.
func kind(err error) string {
	for at := err; at != nil; at = errors.Unwrap(at) {
		if several, ok := at.(interface{ Unwrap() []error }); ok {
			var all []string
			for _, one := range several.Unwrap() {
				if k := kind(one); !slices.Contains(all, k) && len(all) < 5 {
					all = append(all, k)
				}
			}
			return strings.Join(all, "+")
		}
	}
	var no syscall.Errno
	if errors.As(err, &no) {
		return strings.ReplaceAll(no.Error(), " ", "_")
	}
	if f := faultOf(context.Background(), err); f.Code != "failed" {
		if f.Server != "" && plain.MatchString(f.Server) {
			return f.Code + "/" + f.Server
		}
		return f.Code
	}
	for next := errors.Unwrap(err); next != nil; next = errors.Unwrap(err) {
		err = next
	}
	if c, ok := err.(interface{ Code() int }); ok { // SQLite's
		return fmt.Sprintf("%T:%d", err, c.Code())
	}
	return fmt.Sprintf("%T", err)
}
