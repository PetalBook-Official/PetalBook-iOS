// Command lib is the C library the app links (scripts/engine.sh). What the
// functions do is said in package bind; here are only the types of C.
//
// Every function returns at once. Those with a call answer through PBDone, once.
package main

/*
#include <stdint.h>
#include <stdlib.h>

// A text of the app's, only read, and only during the call.
typedef const char *PBText;

// fault is NULL, or JSON. answer has size bytes. Both are gone when it returns.
typedef void (*PBDone)(int64_t call, const char *fault, const void *answer, int64_t size);
typedef void (*PBToken)(int64_t engine, int64_t request, int32_t fresh);
typedef void (*PBChanged)(int64_t engine);

static inline void pbDone(PBDone f, int64_t call, const char *fault, const void *answer, int64_t size) { f(call, fault, answer, size); }
static inline void pbToken(PBToken f, int64_t engine, int64_t request, int32_t fresh) { f(engine, request, fresh); }
static inline void pbChanged(PBChanged f, int64_t engine) { f(engine); }
*/
import "C"

import (
	"unsafe"

	"petalbook.app/ios/engine/bind"
)

type app struct {
	done    C.PBDone
	token   C.PBToken
	changed C.PBChanged
}

func (a app) Done(call int64, fault, answer []byte) {
	var why *C.char
	if fault != nil {
		why = C.CString(string(fault))
		defer C.free(unsafe.Pointer(why))
	}
	C.pbDone(a.done, C.int64_t(call), why, unsafe.Pointer(unsafe.SliceData(answer)), C.int64_t(len(answer)))
}

func (a app) Token(engine, request int64, fresh bool) {
	var f C.int32_t
	if fresh {
		f = 1
	}
	C.pbToken(a.token, C.int64_t(engine), C.int64_t(request), f)
}

func (a app) Changed(engine int64) { C.pbChanged(a.changed, C.int64_t(engine)) }

func text(s C.PBText) string { return C.GoString((*C.char)(s)) }

var b *bind.Bind

// PBStart comes before everything else, once.
//
//export PBStart
func PBStart(done C.PBDone, token C.PBToken, changed C.PBChanged) {
	b = bind.New(app{done, token, changed})
}

//export PBOpen
func PBOpen(call, engine C.int64_t, options C.PBText) {
	b.Open(int64(call), int64(engine), []byte(text(options)))
}

//export PBClose
func PBClose(call, engine C.int64_t) { b.Close(int64(call), int64(engine)) }

//export PBSignOut
func PBSignOut(call, engine C.int64_t) { b.SignOut(int64(call), int64(engine)) }

//export PBForget
func PBForget(call C.int64_t, dir, origin, person C.PBText) {
	b.Forget(int64(call), text(dir), text(origin), text(person))
}

//export PBSpaces
func PBSpaces(call, engine C.int64_t) { b.Spaces(int64(call), int64(engine)) }

//export PBKeep
func PBKeep(call, engine C.int64_t, space C.PBText) {
	b.Keep(int64(call), int64(engine), text(space))
}

//export PBDrop
func PBDrop(call, engine C.int64_t, id C.PBText, sure C.int32_t) {
	b.Drop(int64(call), int64(engine), text(id), sure != 0)
}

//export PBSyncNow
func PBSyncNow(call, engine C.int64_t) { b.SyncNow(int64(call), int64(engine)) }

// PBState is JSON, freed with PBFree, or NULL.
//
//export PBState
func PBState(engine C.int64_t) *C.char {
	s := b.State(int64(engine))
	if s == nil {
		return nil
	}
	return C.CString(string(s))
}

//export PBFree
func PBFree(s *C.char) { C.free(unsafe.Pointer(s)) }

//export PBEvent
func PBEvent(engine C.int64_t, event C.int32_t) { b.Event(int64(engine), int(event)) }

//export PBQuiet
func PBQuiet(call, engine C.int64_t) { b.Quiet(int64(call), int64(engine)) }

//export PBResume
func PBResume(engine C.int64_t) { b.Resume(int64(engine)) }

//export PBHandle
func PBHandle(call, engine C.int64_t, request C.PBText) {
	b.Handle(int64(call), int64(engine), []byte(text(request)))
}

//export PBRead
func PBRead(call, body, most C.int64_t) { b.Read(int64(call), int64(body), int(most)) }

//export PBCloseBody
func PBCloseBody(body C.int64_t) { b.CloseBody(int64(body)) }

//export PBCancel
func PBCancel(call C.int64_t) { b.Cancel(int64(call)) }

//export PBTokenAnswer
func PBTokenAnswer(request C.int64_t, answer C.PBText) {
	b.Token(int64(request), []byte(text(answer)))
}

//export PBHeld
func PBHeld() C.int64_t { return C.int64_t(b.Held()) }

func main() {}
