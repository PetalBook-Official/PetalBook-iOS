// Command lib is the trial as a C library. Strings and buffers it returns are freed with P0Free.
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"encoding/json"
	"path/filepath"
	"sync"
	"unsafe"

	"petalbook.app/enginep0/p0"
)

//export P0Run
func P0Run(dir, op *C.char, pages C.int) *C.char {
	b, _ := json.Marshal(p0.Run(C.GoString(dir), C.GoString(op), int(pages)))
	return C.CString(string(b))
}

//export P0Handle
func P0Handle(dir, method, path *C.char, body unsafe.Pointer, size C.int, status *C.int) *C.char {
	code, b := p0.Handle(C.GoString(dir), C.GoString(method), C.GoString(path), C.GoBytes(body, size))
	*status = C.int(code)
	return C.CString(string(b))
}

var (
	mu   sync.Mutex
	stop chan struct{}
	done chan string
)

// P0SaveStart saves without end in dir/1000, until P0SaveStop or the end of the process.
//
//export P0SaveStart
func P0SaveStart(dir *C.char) {
	mu.Lock()
	defer mu.Unlock()
	if stop != nil {
		return
	}
	stop, done = make(chan struct{}), make(chan string, 1)
	go func(home string, stop chan struct{}, done chan string) {
		t, err := p0.Open(home)
		if err == nil {
			err = t.SaveForever(stop)
			t.Close()
		}
		if err != nil {
			done <- err.Error()
		}
		close(done)
	}(filepath.Join(C.GoString(dir), "1000"), stop, done)
}

// P0SaveStop ends it and gives what went wrong, or an empty string.
//
//export P0SaveStop
func P0SaveStop() *C.char {
	mu.Lock()
	defer mu.Unlock()
	if stop == nil {
		return C.CString("not started")
	}
	close(stop)
	text := <-done
	stop = nil
	return C.CString(text)
}

//export P0Free
func P0Free(p unsafe.Pointer) { C.free(p) }

func main() {}
