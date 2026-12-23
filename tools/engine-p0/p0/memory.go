//go:build darwin

package p0

/*
#include <mach/mach.h>
#include <stdint.h>

static uint64_t footprint(void) {
	task_vm_info_data_t info;
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return 0;
	return info.phys_footprint;
}
*/
import "C"

import (
	"runtime"
	"runtime/debug"
	"time"
)

func footprintMB() float64 { return float64(C.footprint()) / 1e6 }

// measure times f and samples the footprint of the whole process every 2 ms.
// base is the footprint just before, after Go has given back what it can.
func measure(f func() error) (ms, base, peak float64, err error) {
	runtime.GC()
	debug.FreeOSMemory()
	base = footprintMB()
	stop, done := make(chan struct{}), make(chan float64)
	go func() {
		peak := base
		tick := time.NewTicker(2 * time.Millisecond)
		defer tick.Stop()
		for {
			select {
			case <-tick.C:
				peak = max(peak, footprintMB())
			case <-stop:
				done <- max(peak, footprintMB())
				return
			}
		}
	}()
	start := time.Now()
	err = f()
	ms = float64(time.Since(start).Microseconds()) / 1000
	close(stop)
	return ms, base, <-done, err
}
