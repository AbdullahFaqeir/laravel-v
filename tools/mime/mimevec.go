// mimevec writes laravel/mime/testdata/vectors.txt from Go 1.27's mime and
// mime/multipart packages. It runs in a module holding copies of them
// (gen/mime27, gen/textproto27): go run . <file> <random bodies>.
package main

import (
	"bufio"
	"encoding/hex"
	"errors"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"io"
	"math/rand"
	"os"
	"slices"
	"strconv"
	"strings"

	mime "gen/mime27"
	"gen/mime27/multipart"
)

func hx(s string) string { return hex.EncodeToString([]byte(s)) }

func literals(file string) []string {
	fs := token.NewFileSet()
	f, err := parser.ParseFile(fs, file, nil, 0)
	if err != nil {
		panic(err)
	}
	var list []string
	ast.Inspect(f, func(n ast.Node) bool {
		if lit, ok := n.(*ast.BasicLit); ok && lit.Kind == token.STRING {
			if s, err := strconv.Unquote(lit.Value); err == nil {
				list = append(list, s)
			}
		}
		return true
	})
	return list
}

func media(v string) string {
	mt, params, err := mime.ParseMediaType(v)
	if err != nil {
		return "ERR " + mt + "\n"
	}
	var b strings.Builder
	b.WriteString("OK " + mt + "\n")
	keys := slices.Sorted(func(yield func(string) bool) {
		for k := range params {
			if !yield(k) {
				return
			}
		}
	})
	for _, k := range keys {
		b.WriteString(k + "=" + params[k] + "\n")
	}
	return b.String()
}

func parts(body, boundary string) string {
	r := multipart.NewReader(strings.NewReader(body), boundary)
	var b strings.Builder
	for n := 0; n < 200; n++ {
		p, err := r.NextPart()
		if errors.Is(err, io.EOF) && err == io.EOF {
			b.WriteString("END\n")
			return b.String()
		}
		if err != nil {
			b.WriteString("FAIL\n")
			return b.String()
		}
		b.WriteString("PART\n")
		keys := slices.Sorted(func(yield func(string) bool) {
			for k := range p.Header {
				if !yield(k) {
					return
				}
			}
		})
		for _, k := range keys {
			b.WriteString("H " + k + ": " + strings.Join(p.Header[k], "\x00") + "\n")
		}
		b.WriteString("NAME " + p.FormName() + "\nFILE " + p.FileName() + "\n")
		data, err := io.ReadAll(p)
		b.WriteString("DATA " + hx(string(data)) + "\n")
		if err != nil {
			// The web layer stops at a part it can't read.
			b.WriteString("ERR\n")
			return b.String()
		}
	}
	return b.String()
}

func main() {
	f, _ := os.Create(os.Args[1])
	defer f.Close()
	w := bufio.NewWriter(f)
	defer w.Flush()
	r := rand.New(rand.NewSource(1027))
	// GOROOT names a Go 1.27 source tree, whose tests supply the strings.
	src := os.Getenv("GOROOT") + "/src/mime/"
	seen := map[string]bool{}
	m := func(v string) {
		if seen[v] {
			return
		}
		seen[v] = true
		fmt.Fprintf(w, "m\t%s\t\t%s\n", hx(v), hx(media(v)))
	}
	lits := literals(src + "mediatype_test.go")
	for _, l := range lits {
		m(l)
	}
	frags := []string{"text/html", "form-data", "multipart/form-data", ";", " ", "\t", "name", "=", "\"", "a b",
		"\\\"", "boundary", "filename", "*", "*0", "*1", "*0*", "*1*", "''", "utf-8'en'", "%41", "%4", "%zz", "UTF-8''",
		"x", "\u00a0", "\u0085", "TEXT/HTML", "\xff", "é", ",", "/", "a/b/c", "name=\"x\"", "\r\n", "us-ascii'", "''%20"}
	for i := 0; i < 20000; i++ {
		var b strings.Builder
		for k := 1 + r.Intn(9); k > 0; k-- {
			b.WriteString(frags[r.Intn(len(frags))])
		}
		m(b.String())
	}
	// Multipart bodies.
	mp := func(body, boundary string) {
		key := boundary + "\x00" + body
		if seen[key] {
			return
		}
		seen[key] = true
		fmt.Fprintf(w, "p\t%s\t%s\t%s\n", hx(body), hx(boundary), hx(parts(body, boundary)))
	}
	for _, l := range literals(src + "multipart/multipart_test.go") {
		if strings.Contains(l, "--") {
			for _, bd := range []string{"MyBoundary", "boundary", "AaB03x", "abc", "--", ""} {
				mp(l, bd)
				mp(strings.ReplaceAll(l, "\n", "\r\n"), bd)
			}
		}
	}
	names := []string{"name", "tags[]", "items[0][sku]", "", "file", "a b", "é", "x\"y"}
	values := []string{"", "hello", "a\r\nb", "--bound", "\r\n--bound", "--boundx", "=41=42", "soft=\r\nbreak", "bad=zz",
		strings.Repeat("x", 4200), strings.Repeat("y", 4095) + "\n", "\xff\x00", "line\n", "trail= \r\n"}
	headers := []string{"", "Content-Type: text/plain\r\n", "Content-Transfer-Encoding: quoted-printable\r\n",
		"content-transfer-encoding: QUOTED-PRINTABLE\r\n", "X-Long: a\r\n b\r\n\tc\r\n", " bad\r\n", "NoColon\r\n",
		"Bad Key: v\r\n", "X: \x01\r\n", "Content-Disposition: attachment; name=\"z\"\r\n"}
	count, _ := strconv.Atoi(os.Args[2])
	for i := 0; i < count; i++ {
		bd := []string{"bound", "b", "----WebKitFormBoundary7MA4YWxkTrZu0gW"}[r.Intn(3)]
		nl := "\r\n"
		if r.Intn(5) == 0 {
			nl = "\n"
		}
		var b strings.Builder
		if r.Intn(4) == 0 {
			b.WriteString("preamble" + nl)
		}
		for k := r.Intn(4); k >= 0; k-- {
			b.WriteString("--" + bd + []string{"", " ", "\t"}[r.Intn(3)] + nl)
			disp := "Content-Disposition: form-data; name=\"" + names[r.Intn(len(names))] + "\""
			if r.Intn(3) == 0 {
				disp += "; filename=\"" + []string{"a.txt", "", "dir/x.png", "C:\\x\\y.pdf", "../e"}[r.Intn(5)] + "\""
			}
			if r.Intn(10) > 0 {
				b.WriteString(disp + nl)
			}
			b.WriteString(headers[r.Intn(len(headers))])
			b.WriteString(nl)
			b.WriteString(values[r.Intn(len(values))])
			b.WriteString(nl)
		}
		end := []string{"--" + bd + "--" + nl, "--" + bd + "--", "--" + bd + "-- " + nl + "epilogue", "", "--" + bd + nl}[r.Intn(5)]
		b.WriteString(end)
		body := b.String()
		mp(body, bd)
		if len(body) > 0 {
			bs := []byte(body)
			j := r.Intn(len(bs))
			switch r.Intn(3) {
			case 0:
				bs = bs[:j]
			case 1:
				bs[j] = "-\r\n= abx"[r.Intn(8)]
			case 2:
				bs = append(bs[:j], bs[j+1:]...)
			}
			mp(string(bs), bd)
		}
	}
}
