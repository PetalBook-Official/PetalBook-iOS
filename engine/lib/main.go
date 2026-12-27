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
// A request that the app makes for an engine. head is JSON, and only lent.
typedef void (*PBSend)(int64_t request, const char *head);
typedef void (*PBOnRequest)(int64_t request);
typedef void (*PBLog)(int32_t isError, const char *line);

static inline void pbDone(PBDone f, int64_t call, const char *fault, const void *answer, int64_t size) { f(call, fault, answer, size); }
static inline void pbToken(PBToken f, int64_t engine, int64_t request, int32_t fresh) { f(engine, request, fresh); }
static inline void pbChanged(PBChanged f, int64_t engine) { f(engine); }
static inline void pbSend(PBSend f, int64_t request, const char *head) { f(request, head); }
static inline void pbOnRequest(PBOnRequest f, int64_t request) { f(request); }
static inline void pbLog(PBLog f, int32_t isError, const char *line) { f(isError, line); }
*/
import "C"

import (
	"bytes"
	"unsafe"

	"petalbook.app/ios/engine/bind"
)

type app struct {
	done    C.PBDone
	token   C.PBToken
	changed C.PBChanged
	send    C.PBSend
	stop    C.PBOnRequest
	more    C.PBOnRequest
	log     C.PBLog
}

func (a app) Done(call int64, fault, answer []byte) {
	var why *C.char
	if fault != nil {
		why = C.CString(string(fault))
		defer C.free(unsafe.Pointer(why))
	}
	C.pbDone(a.done, C.int64_t(call), why, unsafe.Pointer(unsafe.SliceData(answer)), C.int64_t(len(answer)))
}

func truth(is bool) C.int32_t {
	if is {
		return 1
	}
	return 0
}

func (a app) Token(engine, request int64, fresh bool) {
	C.pbToken(a.token, C.int64_t(engine), C.int64_t(request), truth(fresh))
}

func (a app) Changed(engine int64) { C.pbChanged(a.changed, C.int64_t(engine)) }

func (a app) Send(request int64, head []byte) {
	h := C.CString(string(head))
	defer C.free(unsafe.Pointer(h))
	C.pbSend(a.send, C.int64_t(request), h)
}

func (a app) Stop(request int64) { C.pbOnRequest(a.stop, C.int64_t(request)) }
func (a app) More(request int64) { C.pbOnRequest(a.more, C.int64_t(request)) }

func (a app) Log(isError bool, line string) {
	l := C.CString(line)
	defer C.free(unsafe.Pointer(l))
	C.pbLog(a.log, truth(isError), l)
}

func text(s C.PBText) string { return C.GoString((*C.char)(s)) }

var b *bind.Bind

// PBStart comes before everything else, once.
//
//export PBStart
func PBStart(done C.PBDone, token C.PBToken, changed C.PBChanged, send C.PBSend, stop, more C.PBOnRequest, log C.PBLog) {
	b = bind.New(app{done, token, changed, send, stop, more, log})
}

//export PBOpen
func PBOpen(call, engine C.int64_t, options C.PBText) {
	b.Open(int64(call), int64(engine), []byte(text(options)))
}

// PBOpenLocal opens the pages of the device without an account. options are
// {"dir", "lang"}. PBHandle, PBEvent, PBQuiet, PBResume and PBClose take the engine.
//
//export PBOpenLocal
func PBOpenLocal(call, engine C.int64_t, options C.PBText) {
	b.OpenLocal(int64(call), int64(engine), []byte(text(options)))
}

//export PBClose
func PBClose(call, engine C.int64_t) { b.Close(int64(call), int64(engine)) }

//export PBSignOut
func PBSignOut(call, engine C.int64_t, how, exportTo C.PBText) {
	b.SignOut(int64(call), int64(engine), text(how), text(exportTo))
}

//export PBExport
func PBExport(call, engine C.int64_t, id, dir C.PBText) {
	b.Export(int64(call), int64(engine), text(id), text(dir))
}

//export PBForget
func PBForget(call C.int64_t, dir, origin, person, how, exportTo C.PBText) {
	b.Forget(int64(call), text(dir), text(origin), text(person), text(how), text(exportTo))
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

//export PBMetered
func PBMetered(engine C.int64_t, on C.int32_t) { b.Metered(int64(engine), on != 0) }

//export PBQuiet
func PBQuiet(call, engine C.int64_t) { b.Quiet(int64(call), int64(engine)) }

//export PBResume
func PBResume(engine C.int64_t) { b.Resume(int64(engine)) }

// PBHandle takes the body of the request as it is: size bytes, only read during
// the call. NULL is none.
//
//export PBHandle
func PBHandle(call, engine C.int64_t, request C.PBText, body unsafe.Pointer, size C.int64_t) {
	var content []byte
	if body != nil {
		content = bytes.Clone(unsafe.Slice((*byte)(body), int(size)))
	}
	b.Handle(int64(call), int64(engine), []byte(text(request)), content)
}

// PBSendMore writes the next bytes of a request's body to into, at most so many:
// how many there are, 0 at the end, and -1 when the body breaks off. It may wait
// for the disk.
//
//export PBSendMore
func PBSendMore(request C.int64_t, into unsafe.Pointer, most C.int64_t) C.int64_t {
	return C.int64_t(b.SendMore(int64(request), unsafe.Slice((*byte)(into), int(most))))
}

//export PBAnswer
func PBAnswer(request C.int64_t, head C.PBText) { b.Answer(int64(request), []byte(text(head))) }

// PBData gives more of an answer. 0: the app holds the rest back until it is told.
//
//export PBData
func PBData(request C.int64_t, data unsafe.Pointer, size C.int64_t) C.int32_t {
	return truth(b.Data(int64(request), unsafe.Slice((*byte)(data), int(size))))
}

// PBEnd ends an answer. why is NULL after a whole one.
//
//export PBEnd
func PBEnd(request C.int64_t, why C.PBText) {
	if why == nil {
		b.End(int64(request), "")
	} else {
		b.End(int64(request), "the app: "+text(why))
	}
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
