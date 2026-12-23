// Command index makes sample pages, or indexes them in a process of its own: index <folder> <generate|index> <pages>
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strconv"

	"petalbook.app/enginep0/p0"
)

func main() {
	pages, err := strconv.Atoi(os.Args[3])
	if err != nil {
		panic(err)
	}
	r := p0.Run(os.Args[1], os.Args[2], pages)
	b, _ := json.Marshal(r)
	fmt.Println(string(b))
	if r["error"] != nil {
		os.Exit(1)
	}
}
