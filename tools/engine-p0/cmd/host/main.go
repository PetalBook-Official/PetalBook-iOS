// Command host runs the trial on a Mac, with 20 real kills: a check of the trial itself, not of a phone.
package main

import (
	"encoding/json"
	"fmt"
	"math/rand/v2"
	"os"
	"os/exec"
	"path/filepath"
	"time"

	"petalbook.app/enginep0/p0"
)

func main() {
	if len(os.Args) == 3 && os.Args[1] == "forever" {
		t, err := p0.Open(filepath.Join(os.Args[2], "1000"))
		if err == nil {
			err = t.SaveForever(nil)
		}
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	dir, err := os.MkdirTemp("", "engine-p0-")
	if err != nil {
		panic(err)
	}
	defer os.RemoveAll(dir)
	show := func(r p0.Result) p0.Result { delete(r, "each"); b, _ := json.Marshal(r); fmt.Println(string(b)); return r }
	for _, n := range []int{1000, 10000} {
		for _, op := range []string{"generate", "index", "open", "search", "save"} {
			show(p0.Run(dir, op, n))
		}
	}
	bad, last := 0, 0
	for range 20 {
		c := exec.Command(os.Args[0], "forever", dir)
		c.Stderr = os.Stderr
		if err := c.Start(); err != nil {
			panic(err)
		}
		time.Sleep(time.Duration(300+rand.IntN(700)) * time.Millisecond)
		c.Process.Kill()
		c.Wait()
		r := p0.Run(dir, "check", 1000)
		acked, _ := r["acked"].(int)
		if ps, _ := r["problems"].([]string); r["error"] != nil || len(ps) > 0 || acked <= last {
			bad++
			show(r)
		}
		last = acked
	}
	fmt.Printf("20 kills, %d answered saves, %d with a problem\n", last, bad)
	code, b := p0.Handle(dir, "PUT", "/device/api/pages/7", []byte(`{"body":"from the page 页面\n"}`))
	fmt.Println(code, string(b))
}
