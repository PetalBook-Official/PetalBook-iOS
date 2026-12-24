// Package p0 is a trial, thrown away afterwards: the parts of Core's engine that need no Git (the page format and the
// index, with its SQLite), on a phone. A page is saved the way the engine saves one: a journal record, a new file
// beside the old one, a rename, each flushed to the disk itself (Go's Sync is F_FULLFSYNC here), then the index.
package p0

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"maps"
	"math/rand/v2"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"petalbook.app/core/engine/filestore"
	"petalbook.app/core/engine/index"
	"petalbook.app/core/engine/page"
	"petalbook.app/core/engine/space"
)

type source struct{ root string }

func (s source) abs(rel string) string { return filepath.Join(s.root, filepath.FromSlash(rel)) }

func (s source) Walk(file func(index.FileInfo) error, dir func(string) error) error {
	return filepath.WalkDir(s.root, func(p string, e fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(s.root, p)
		rel = filepath.ToSlash(rel)
		switch {
		case rel == ".":
			return nil
		case e.IsDir() && strings.HasPrefix(e.Name(), "."):
			return filepath.SkipDir
		case e.IsDir():
			return dir(rel)
		case !strings.HasSuffix(rel, ".md") || strings.HasPrefix(e.Name(), "."):
			return nil
		}
		info, err := s.Stat(rel)
		if err != nil {
			return err
		}
		return file(info)
	})
}

func (s source) Read(rel string) ([]byte, error) { return os.ReadFile(s.abs(rel)) }

func (s source) Stat(rel string) (index.FileInfo, error) {
	fi, err := os.Lstat(s.abs(rel))
	if err != nil {
		return index.FileInfo{}, err
	}
	return index.FileInfo{Rel: rel, Size: fi.Size(), MtimeNs: fi.ModTime().UnixNano()}, nil
}

func (s source) DirExists(rel string) bool {
	fi, err := os.Lstat(s.abs(rel))
	return err == nil && fi.IsDir()
}

// Trial is one space's folder, open.
type Trial struct {
	dir string // holds space/, index.db, journal, acked
	src source
	x   *index.Index
	mu  sync.Mutex
}

func Open(dir string) (*Trial, error) {
	t := &Trial{dir: dir, src: source{filepath.Join(dir, "space")}}
	if err := os.MkdirAll(t.src.root, 0o755); err != nil {
		return nil, err
	}
	var err error
	t.x, err = index.OpenWith(filepath.Join(dir, "index.db"), t.src.root, Limits)
	return t, err
}

func (t *Trial) Close() error { return t.x.Close() }

var words = strings.Fields("the page team note plan review draft meeting release design engine server phone offline copy " +
	"commit history search folder picture table list owner deadline question answer result test change update idea")
var han = []rune("的一是在不了有和人这中大为上个国我以要他时来用们生到作地于出就分对成会可主发年动同工也能下过子说产种面而方后多定行学法所民得经页笔记团队计划会议设计发布服务手机离线历史搜索文件图片表格列表问题结果测试修改更新想法总结细节")

func text(r *rand.Rand, size int) string {
	var b strings.Builder
	for b.Len() < size {
		if r.IntN(2) == 0 {
			for range 6 + r.IntN(12) {
				b.WriteString(words[r.IntN(len(words))] + " ")
			}
			b.WriteString(". ")
		} else {
			for range 10 + r.IntN(30) {
				b.WriteRune(han[r.IntN(len(han))])
			}
			b.WriteString("。")
		}
		if r.IntN(4) == 0 {
			b.WriteString("\n\n")
		}
	}
	return b.String() + "\n"
}

func rel(n int) string { return fmt.Sprintf("area-%02d/笔记-%02d/page-%05d.md", n/500, n/20%25, n) }

// Generate writes made-up pages of about 1 to 8 KB, the same for the same number.
func (t *Trial) Generate(pages int) error {
	r := rand.New(rand.NewPCG(1, 2))
	// An hour between two pages: ids made within a moment may be the same.
	first := time.Date(2020, 1, 1, 0, 0, 0, 0, time.UTC)
	for n := range pages {
		p := t.src.abs(rel(n))
		if n%20 == 0 {
			if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
				return err
			}
		}
		head := fmt.Sprintf("---\nid: %s\ntitle: Page %05d\ncreated: 2026-01-01\ntags: [t%d]\n---\n", page.NewID(first.Add(time.Duration(n)*time.Hour)), n, n%40)
		if err := os.WriteFile(p, []byte(head+text(r, 1000+r.IntN(6600))), 0o644); err != nil {
			return err
		}
	}
	return nil
}

func flushed(name string, flag int, data []byte) error {
	f, err := os.OpenFile(name, flag, 0o644)
	if err != nil {
		return err
	}
	_, err = f.Write(data)
	if err == nil {
		err = f.Sync()
	}
	return errors.Join(err, f.Close())
}

// Save replaces the body of page n and answers when it is on the disk and in the index.
func (t *Trial) Save(n int, body string) error {
	t.mu.Lock()
	defer t.mu.Unlock()
	at := t.src.abs(rel(n))
	old, err := os.ReadFile(at)
	if err != nil {
		return err
	}
	doc := page.Parse(old)
	doc.SetBody(body)
	data := doc.Bytes()
	record := binary.LittleEndian.AppendUint32(nil, uint32(len(data)))
	if err := flushed(filepath.Join(t.dir, "journal"), os.O_CREATE|os.O_WRONLY|os.O_TRUNC, append(record, data...)); err != nil {
		return err
	}
	tmp := filepath.Join(filepath.Dir(at), ".petalbook-w-p0")
	if err := flushed(tmp, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, data); err != nil {
		return err
	}
	if err := os.Rename(tmp, at); err != nil {
		return err
	}
	d, err := os.Open(filepath.Dir(at))
	if err != nil {
		return err
	}
	if err := errors.Join(d.Sync(), d.Close()); err != nil {
		return err
	}
	fi, err := t.src.Stat(rel(n))
	if err != nil {
		return err
	}
	_, err = t.x.Put(fi.Rel, data, fi.MtimeNs)
	return err
}

func (t *Trial) search(q string) (int, error) {
	r, err := t.x.List(index.Query{Text: q, Limit: 50})
	return len(r.Items), err
}

func body(n int) string {
	return fmt.Sprintf("counter%09d\n\n", n) + text(rand.New(rand.NewPCG(3, uint64(n))), 4000)
}

// SaveForever saves pages in turn and notes every save that was answered, until the process ends or stop is closed.
func (t *Trial) SaveForever(stop <-chan struct{}) error {
	acked, err := os.OpenFile(filepath.Join(t.dir, "acked"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		return err
	}
	defer acked.Close()
	for n := t.lastAcked() + 1; ; n++ {
		select {
		case <-stop:
			return nil
		default:
		}
		if err := t.Save(n%50, body(n)); err != nil {
			return err
		}
		if _, err := fmt.Fprintf(acked, "%09d\n", n); err != nil {
			return err
		}
	}
}

func (t *Trial) lastAcked() int {
	b, _ := os.ReadFile(filepath.Join(t.dir, "acked"))
	if len(b) < 10 {
		return 0
	}
	n, _ := strconv.Atoi(string(b[len(b)-10 : len(b)-1]))
	return n
}

// Check looks for every save that was answered (the last one of each of the 50 pages), in the files and in the index.
func (t *Trial) Check() (acked int, problems []string, err error) {
	if _, err = t.x.Sync(t.src, false); err != nil {
		return 0, nil, err
	}
	acked = t.lastAcked()
	for n := max(1, acked-49); n <= acked; n++ {
		b, err := os.ReadFile(t.src.abs(rel(n % 50)))
		if err != nil {
			problems = append(problems, err.Error())
			continue
		}
		// One more save may have reached the disk without its answer.
		found := 0
		if _, after, ok := strings.Cut(string(b), "counter"); ok && len(after) >= 9 {
			found, _ = strconv.Atoi(after[:9])
		}
		if found < n || page.Parse(b).Body != body(found) {
			problems = append(problems, fmt.Sprintf("page %d: has %d, answered %d", n%50, found, n))
		}
		if hits, err := t.search(fmt.Sprintf("counter%09d", found)); err != nil || hits != 1 {
			problems = append(problems, fmt.Sprintf("page %d: %d hits for %d, %v", n%50, hits, found, err))
		}
	}
	ps, err := t.x.Problems()
	for _, p := range ps {
		problems = append(problems, fmt.Sprintf("index: %+v", p))
	}
	return acked, problems, err
}

// drop closes the index and removes it; the next Open makes an empty one.
func (t *Trial) drop() error {
	if err := t.Close(); err != nil {
		return err
	}
	for _, f := range []string{"", "-wal", "-shm"} {
		if err := os.Remove(t.x.Path() + f); err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	return nil
}

// all gives the path of every page that q finds.
func all(x *index.Index, q string) (map[string]bool, error) {
	found := map[string]bool{}
	for next := ""; ; {
		r, err := x.List(index.Query{Text: q, Limit: 200, Cursor: next})
		if err != nil {
			return nil, err
		}
		for _, item := range r.Items {
			found[item.Path] = true
		}
		if next = r.Next; next == "" {
			return found, nil
		}
	}
}

// Compare looks for differences between the index and one made from the same files in one go: every page, and what
// words in the bodies, a tag and titles find.
func (t *Trial) Compare() (problems []string, err error) {
	fresh := &Trial{dir: t.dir, src: t.src}
	if fresh.x, err = index.OpenWith(filepath.Join(t.dir, "fresh.db"), t.src.root, Limits); err != nil {
		return nil, err
	}
	defer func() { err = errors.Join(err, fresh.drop()) }()
	if _, err := fresh.x.Sync(t.src, true); err != nil {
		return nil, err
	}
	a, err := t.x.PagePaths()
	if err != nil {
		return nil, err
	}
	b, err := fresh.x.PagePaths()
	if err != nil {
		return nil, err
	}
	if !maps.Equal(a, b) {
		problems = append(problems, fmt.Sprintf("%d pages, a new index has %d", len(a), len(b)))
	}
	queries := []string{"meeting", "会议", "release design", "离线", "counter", "deadline 搜索", "#t7"}
	for n := 0; n < len(b); n += 97 {
		queries = append(queries, fmt.Sprintf("Page %05d", n))
	}
	for _, q := range queries {
		a, err := all(t.x, q)
		if err != nil {
			return nil, err
		}
		b, err := all(fresh.x, q)
		if err != nil {
			return nil, err
		}
		if !maps.Equal(a, b) || strings.HasPrefix(q, "Page") && len(b) == 0 {
			problems = append(problems, fmt.Sprintf("%q finds %d, in a new index %d", q, len(a), len(b)))
		}
	}
	ps, err := t.x.Problems()
	for _, p := range ps {
		problems = append(problems, fmt.Sprintf("index: %+v", p))
	}
	return problems, err
}

// Limits are what the index may use: the phone's, or none, which is what a computer has.
var Limits = filestore.PhoneIndex

// Result is what one operation gives, as JSON for the app.
type Result map[string]any

func ms(d time.Duration) float64 { return float64(d.Microseconds()) / 1000 }

// Run does one operation in dir/<pages>.
func Run(dir, op string, pages int) (res Result) {
	// "computer:index" is "index" with the limits of a computer.
	Limits = filestore.PhoneIndex
	res = Result{"limits": "phone"}
	if rest, ok := strings.CutPrefix(op, "computer:"); ok {
		op, Limits = rest, index.Limits{}
		res["limits"] = "computer"
	}
	res["op"], res["pages"] = op, pages
	fail := func(err error) Result { res["error"] = err.Error(); return res }
	home := filepath.Join(dir, strconv.Itoa(pages))
	if op == "git" {
		// What stops the engine's own way of opening a space.
		_, err := space.Open(space.Options{Root: filepath.Join(dir, "git-try")})
		if err != nil {
			res["refused"] = err.Error()
		}
		return res
	}
	if op == "generate" {
		if err := os.RemoveAll(home); err != nil {
			return fail(err)
		}
	}
	start := time.Now()
	t, err := Open(home)
	if err != nil {
		return fail(err)
	}
	defer func() { t.Close() }()
	res["openMs"] = ms(time.Since(start))
	switch op {
	case "open":
		n, err := t.x.Count()
		res["count"], res["readyMs"] = n, ms(time.Since(start))
		if err != nil {
			return fail(err)
		}
	case "generate":
		err = t.Generate(pages)
	case "index":
		var st index.Stats
		var took, base, peak float64
		took, base, peak, err = measure(func() (err error) { st, err = t.x.Sync(t.src, true); return })
		res["ms"], res["baseMB"], res["peakMB"], res["moreMB"] = took, base, peak, peak-base
		res["count"], res["problems"] = st.Pages, st.Problems
		if err == nil && (st.Pages != pages || st.Problems != 0) {
			err = fmt.Errorf("indexed %d of %d pages, %d problems", st.Pages, pages, st.Problems)
		}
	case "search":
		var all []float64
		hits := 0
		for _, q := range []string{"meeting", "会议", "release design", "离线", "Page 00042"} {
			for range 5 {
				s := time.Now()
				n, e := t.search(q)
				if e != nil {
					return fail(e)
				}
				if n == 0 {
					return fail(fmt.Errorf("nothing found for %q", q))
				}
				hits += n
				all = append(all, ms(time.Since(s)))
			}
		}
		slices.Sort(all)
		res["medianMs"], res["maxMs"], res["hits"] = all[len(all)/2], all[len(all)-1], hits
	case "save":
		var all []float64
		for n := range 50 {
			s := time.Now()
			if err := t.Save(n, body(n)); err != nil {
				return fail(err)
			}
			all = append(all, ms(time.Since(s)))
		}
		res["each"] = slices.Clone(all)
		slices.Sort(all)
		res["medianMs"], res["p95Ms"], res["maxMs"] = all[24], all[47], all[49]
	case "index-saving":
		// The whole index again, from nothing, with saves all the while: the longest is what someone writing waits for.
		if err := t.drop(); err != nil {
			return fail(err)
		}
		if t, err = Open(home); err != nil {
			return fail(err)
		}
		done := make(chan error, 1)
		s := time.Now()
		go func() { _, err := t.x.Sync(t.src, true); done <- err }()
		var all []float64
		for n, indexing := 0, true; indexing; n++ {
			b := time.Now()
			if err := t.Save(n%50, body(n)); err != nil {
				return fail(err)
			}
			all = append(all, ms(time.Since(b)))
			select {
			case err = <-done:
				indexing = false
			case <-time.After(20 * time.Millisecond):
			}
		}
		res["ms"], res["saves"] = ms(time.Since(s)), len(all)
		slices.Sort(all)
		res["medianMs"], res["maxMs"] = all[len(all)/2], all[len(all)-1]
		n, e := t.x.Count()
		res["count"], err = n, errors.Join(err, e)
	case "index-anew", "index-slices":
		// The first index of a space, the way opening one makes it, in parts of up to 5 seconds, or in short parts, as a
		// sync does later. The process may be ended in the middle.
		if err := t.drop(); err != nil {
			return fail(err)
		}
		if t, err = Open(home); err != nil {
			return fail(err)
		}
		s := time.Now()
		if op == "index-anew" {
			_, err = t.x.SyncOpening(context.Background(), t.src)
		} else {
			_, err = t.x.Sync(t.src, false)
		}
		res["ms"] = ms(time.Since(s))
	case "recover":
		// Opened again after that: what was there, and whether opening finishes it.
		n, e := t.x.Count()
		if e != nil {
			return fail(e)
		}
		s := time.Now()
		if _, err := t.x.SyncOpening(context.Background(), t.src); err != nil {
			return fail(err)
		}
		res["before"], res["ms"] = n, ms(time.Since(s))
		if n, err = t.x.Count(); err != nil {
			return fail(err)
		}
		res["count"] = n
		var problems []string
		problems, err = t.Compare()
		res["problems"] = append([]string{}, problems...)
	case "check":
		var problems []string
		res["acked"], problems, err = t.Check()
		res["problems"] = append([]string{}, problems...)
	default:
		err = fmt.Errorf("no operation %q", op)
	}
	if err != nil {
		return fail(err)
	}
	return res
}

// Handle answers a request of the page, as the engine's web server would.
func Handle(dir, method, path string, sent []byte) (int, []byte) {
	answer := func(status int, v any) (int, []byte) { b, _ := json.Marshal(v); return status, b }
	if method != "PUT" || path != "/device/api/pages/7" {
		return answer(404, Result{"error": "no such route"})
	}
	var in struct{ Body string }
	if err := json.Unmarshal(sent, &in); err != nil {
		return answer(400, Result{"error": err.Error(), "bytes": len(sent)})
	}
	t, err := Open(filepath.Join(dir, "1000"))
	if err != nil {
		return answer(500, Result{"error": err.Error()})
	}
	defer t.Close()
	if err := t.Save(7, in.Body); err != nil {
		return answer(500, Result{"error": err.Error()})
	}
	b, err := os.ReadFile(t.src.abs(rel(7)))
	if err != nil {
		return answer(500, Result{"error": err.Error()})
	}
	return answer(200, Result{"bytes": len(sent), "body": page.Parse(b).Body})
}
