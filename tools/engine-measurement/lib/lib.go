// Command lib is the engine as a C library for the test app. Every string it
// returns is JSON or plain text and is freed with EngineFree.
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"encoding/json"
	"unsafe"

	"enginemeasurement/engine"
)

func config(s *C.char) (engine.Config, error) {
	var c engine.Config
	err := json.Unmarshal([]byte(C.GoString(s)), &c)
	return c, err
}

func answer(v any) *C.char {
	data, err := json.Marshal(v)
	if err != nil {
		return C.CString(`{"error":"cannot encode"}`)
	}
	return C.CString(string(data))
}

//export EngineOps
func EngineOps() *C.char { return answer(engine.Ops) }

//export EngineRun
func EngineRun(json *C.char) *C.char {
	c, err := config(json)
	if err != nil {
		return answer(engine.Result{Error: err.Error()})
	}
	return answer(engine.Run(c))
}

//export EngineStress
func EngineStress(json *C.char) *C.char {
	c, err := config(json)
	if err == nil {
		err = engine.Stress(c)
	}
	if err != nil {
		return C.CString(err.Error())
	}
	return C.CString("")
}

//export EngineStop
func EngineStop() { engine.Stop() }

//export EngineUnfinished
func EngineUnfinished(dir *C.char) C.int {
	if engine.Unfinished(C.GoString(dir)) {
		return 1
	}
	return 0
}

//export EngineCheck
func EngineCheck(dir *C.char) *C.char { return answer(engine.Check(C.GoString(dir))) }

//export EngineProgress
func EngineProgress() *C.char { return C.CString(engine.Progress()) }

//export EngineFree
func EngineFree(s *C.char) { C.free(unsafe.Pointer(s)) }

func main() {}
