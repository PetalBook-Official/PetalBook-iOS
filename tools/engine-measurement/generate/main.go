// Command generate makes the test spaces as bare repositories with the system git.
// The same flags always give the same commits.
//
//	go run ./generate -out <folder outside this repository> -space small,small-images,big,big-images
package main

import (
	"bufio"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"math/rand/v2"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

type space struct {
	pages, commits, images int
}

var spaces = map[string]space{
	"small":        {1000, 2000, 0},
	"small-images": {1000, 2000, 200},
	"big":          {10000, 20000, 0},
	"big-images":   {10000, 20000, 200},
}

const (
	imageSize = 2_000_000
	upstream  = 50
)

var (
	english = strings.Fields("the page team note plan review draft meeting release design " +
		"engine server phone offline copy commit history search folder picture table list " +
		"owner deadline question answer result test change update idea summary detail " +
		"we will should can must before after with without and or but because so then")
	chinese = []rune("的一是在不了有和人这中大为上个国我以要他时来用们生到作地于出就分对成会可主发年动同工也能下过子说产种面而方后多定行学法所民得经页笔记团队计划会议设计发布服务手机离线历史搜索文件图片表格列表问题结果测试修改更新想法总结细节")
)

func sentence(r *rand.Rand) string {
	var b strings.Builder
	if r.IntN(2) == 0 {
		for range 6 + r.IntN(12) {
			b.WriteString(english[r.IntN(len(english))] + " ")
		}
		return strings.TrimSpace(b.String()) + ". "
	}
	for range 10 + r.IntN(30) {
		b.WriteRune(chinese[r.IntN(len(chinese))])
	}
	return b.String() + "。"
}

func paragraph(r *rand.Rand) string {
	var b strings.Builder
	if r.IntN(4) == 0 {
		b.WriteString("## " + sentence(r) + "\n\n")
	}
	for range 2 + r.IntN(4) {
		b.WriteString(sentence(r))
	}
	return b.String() + "\n\n"
}

// page is about 1 to 8 KB of Markdown.
func page(r *rand.Rand, n int) []string {
	parts := []string{fmt.Sprintf("# Page %d %s\n\n", n, sentence(r))}
	for size, want := 0, 1000+r.IntN(6600); size < want; {
		p := paragraph(r)
		parts = append(parts, p)
		size += len(p)
	}
	return parts
}

func pagePath(n, pages int) string {
	folders := max(pages/20, 1)
	f := n % folders
	return fmt.Sprintf("area-%02d/笔记-%02d/page-%05d.md", f/25, f%25, n)
}

func main() {
	out := flag.String("out", "", "folder for the repositories")
	names := flag.String("space", "small", "comma-separated: small, small-images, big, big-images")
	flag.Parse()
	if *out == "" {
		log.Fatal("-out is required")
	}
	for _, name := range strings.Split(*names, ",") {
		s, ok := spaces[name]
		if !ok {
			log.Fatalf("unknown space %q", name)
		}
		if err := generate(filepath.Join(*out, name+".git"), s); err != nil {
			log.Fatalf("%s: %v", name, err)
		}
		log.Printf("made %s", name)
	}
}

func git(dir string, args ...string) error {
	cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	return cmd.Run()
}

func generate(repo string, s space) error {
	if err := os.RemoveAll(repo); err != nil {
		return err
	}
	if err := os.MkdirAll(repo, 0o755); err != nil {
		return err
	}
	if err := git(repo, "init", "--quiet", "--bare", "--initial-branch=main"); err != nil {
		return err
	}
	cmd := exec.Command("git", "-C", repo, "fast-import", "--quiet", "--done")
	cmd.Stderr = os.Stderr
	in, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	w := bufio.NewWriterSize(in, 1<<20)

	r := rand.New(rand.NewPCG(1, 2))
	noise := rand.NewChaCha8([32]byte{3})
	pages := make([][]string, 0, s.pages+upstream)
	image := make([]byte, imageSize)

	data := func(b []byte) {
		fmt.Fprintf(w, "data %d\n", len(b))
		w.Write(b)
		w.WriteString("\n")
	}
	file := func(path string, b []byte) {
		fmt.Fprintf(w, "M 100644 inline %s\n", path)
		data(b)
	}
	commit := func(ref string, i int, from string) {
		fmt.Fprintf(w, "commit %s\nmark :%d\ncommitter Sample <sample@example.com> %d +0000\n", ref, i+1, 1_700_000_000+i*600)
		data(fmt.Appendf(nil, "Change %d\n", i))
		if from != "" {
			fmt.Fprintf(w, "from %s\n", from)
		}
	}
	create := func() {
		n := len(pages)
		pages = append(pages, page(r, n))
		file(pagePath(n, s.pages), []byte(strings.Join(pages[n], "")))
	}
	edit := func(n int) {
		p := pages[n]
		if len(p) < 3 || (r.IntN(2) == 0 && len(strings.Join(p, "")) < 7500) {
			p = append(p, paragraph(r))
		} else {
			p[1+r.IntN(len(p)-1)] = paragraph(r)
		}
		pages[n] = p
		file(pagePath(n, s.pages), []byte(strings.Join(p, "")))
	}

	pictures := 0
	for i := range s.commits {
		commit("refs/heads/main", i, "")
		if i < s.pages {
			create()
			if s.images > 0 && i%(s.pages/s.images) == 0 {
				noise.Read(image)
				file(fmt.Sprintf("files/image-%03d.jpg", pictures), image)
				pictures++
			}
		} else if i%(s.commits/20) == 0 {
			edit(0) // the page whose history is measured
		} else {
			edit(1 + r.IntN(s.pages-1))
		}
	}
	fmt.Fprintf(w, "reset refs/measure/start\nfrom :%d\n\n", s.commits)
	// The upstream changes never touch page 0, which is the one changed locally.
	for i := range upstream {
		from := ""
		if i == 0 {
			from = fmt.Sprintf(":%d", s.commits)
		}
		commit("refs/measure/next", s.commits+i, from)
		if i%10 == 9 {
			create()
		} else {
			edit(1 + r.IntN(s.pages-1))
		}
	}
	w.WriteString("done\n")
	if err := w.Flush(); err != nil {
		return err
	}
	in.Close()
	if err := cmd.Wait(); err != nil {
		return err
	}

	for _, c := range [][2]string{
		{"http.receivepack", "true"},
		{"uploadpack.hideRefs", "refs/measure"},
		{"receive.autogc", "false"},
		{"gc.auto", "0"},
	} {
		if err := git(repo, "config", c[0], c[1]); err != nil {
			return err
		}
	}
	if err := git(repo, "repack", "-q", "-a", "-d", "-f", "--write-bitmap-index"); err != nil {
		return err
	}
	manifest, _ := json.Marshal(map[string]any{
		"page": pagePath(0, s.pages), "pages": s.pages, "commits": s.commits, "images": s.images,
	})
	return os.WriteFile(filepath.Join(repo, "measure.json"), manifest, 0o644)
}
