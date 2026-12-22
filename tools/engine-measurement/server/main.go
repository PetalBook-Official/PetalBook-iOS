// Command server serves the test spaces over smart HTTP with `git http-backend`
// and takes the results of the app. It has no sign-in: anybody who reaches it can
// push, so it listens on this machine only unless -network is given.
//
//	go run ./server -repos <folder of generate> -results <folder> [-network]
package main

import (
	"encoding/json"
	"flag"
	"io"
	"log"
	"net/http"
	"net/http/cgi"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

var safeName = regexp.MustCompile(`^[A-Za-z0-9._-]{1,100}$`)

func main() {
	repos := flag.String("repos", "", "folder with the repositories")
	results := flag.String("results", "", "folder for the results")
	port := flag.String("port", "8417", "port")
	network := flag.Bool("network", false, "listen on every network interface, not only 127.0.0.1")
	flag.Parse()
	if *repos == "" || *results == "" {
		log.Fatal("-repos and -results are required")
	}
	root, err := filepath.Abs(*repos)
	if err != nil {
		log.Fatal(err)
	}
	execPath, err := exec.Command("git", "--exec-path").Output()
	if err != nil {
		log.Fatal(err)
	}

	mux := http.NewServeMux()
	mux.Handle("/git/", &cgi.Handler{
		Path: filepath.Join(strings.TrimSpace(string(execPath)), "git-http-backend"),
		Root: "/git",
		Env:  []string{"GIT_PROJECT_ROOT=" + root, "GIT_HTTP_EXPORT_ALL=1"},
	})

	// space gives the repository named by ?space=, or answers 404.
	space := func(w http.ResponseWriter, q *http.Request) string {
		name := q.URL.Query().Get("space")
		dir := filepath.Join(root, name+".git")
		if _, err := os.Stat(filepath.Join(dir, "measure.json")); !safeName.MatchString(name) || err != nil {
			http.Error(w, "unknown space", http.StatusNotFound)
			return ""
		}
		return dir
	}
	git := func(dir string, args ...string) error {
		out, err := exec.Command("git", append([]string{"-C", dir}, args...)...).CombinedOutput()
		if err != nil {
			log.Printf("git %v: %v: %s", args, err, out)
		}
		return err
	}
	mux.HandleFunc("GET /manifest", func(w http.ResponseWriter, q *http.Request) {
		if dir := space(w, q); dir != "" {
			http.ServeFile(w, q, filepath.Join(dir, "measure.json"))
		}
	})
	// reset puts main back to where it was generated; advance adds the 50 upstream commits.
	move := func(to string) http.HandlerFunc {
		return func(w http.ResponseWriter, q *http.Request) {
			dir := space(w, q)
			if dir == "" {
				return
			}
			err := git(dir, "update-ref", "refs/heads/main", to)
			if err == nil {
				err = git(dir, "prune", "--expire=now")
			}
			if err != nil {
				http.Error(w, err.Error(), http.StatusInternalServerError)
			}
		}
	}
	mux.HandleFunc("POST /reset", move("refs/measure/start"))
	mux.HandleFunc("POST /advance", move("refs/measure/next"))
	mux.HandleFunc("POST /results", func(w http.ResponseWriter, q *http.Request) {
		name := q.URL.Query().Get("name")
		body, err := io.ReadAll(http.MaxBytesReader(w, q.Body, 10<<20))
		if !safeName.MatchString(name) || err != nil || !json.Valid(body) {
			http.Error(w, "bad results", http.StatusBadRequest)
			return
		}
		if err := os.MkdirAll(*results, 0o755); err == nil {
			err = os.WriteFile(filepath.Join(*results, name+".json"), body, 0o644)
		}
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		log.Printf("results: %s.json", name)
	})

	host := "127.0.0.1"
	if *network {
		host = ""
		log.Print("listening on the network: anybody on it can push to these repositories")
	}
	server := &http.Server{Addr: host + ":" + *port, Handler: mux, ReadHeaderTimeout: 10 * time.Second}
	log.Printf("serving %s on %s", root, server.Addr)
	log.Fatal(server.ListenAndServe())
}
