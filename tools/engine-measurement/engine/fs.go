package engine

/*
#include <stdlib.h>
#include <sys/clonefile.h>
*/
import "C"

import (
	"fmt"
	"os"
	"unsafe"
)

// copyTree replaces dst with an APFS clone of src, which keeps the file times
// that the index compares and takes no space of its own.
func copyTree(src, dst string) error {
	if err := os.RemoveAll(dst); err != nil {
		return err
	}
	s, d := C.CString(src), C.CString(dst)
	defer C.free(unsafe.Pointer(s))
	defer C.free(unsafe.Pointer(d))
	if rc, err := C.clonefile(s, d, 0); rc != 0 {
		return fmt.Errorf("clonefile %s: %w", dst, err)
	}
	return nil
}
