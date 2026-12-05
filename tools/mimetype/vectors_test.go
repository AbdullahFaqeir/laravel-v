package mimetype

// vectors_test.go writes the vectors that laravel/mimetype is checked
// against. Copy it into a checkout of gabriel-vasile/mimetype v1.4.16 and run
//
//	VEC_OUT=/tmp/vectors.tsv go test -run TestWriteVectors .
//
// With VEC_DIR set, every file under that directory is read too (its first
// 4096 bytes), for a wider cross-check than the committed vectors.
//
// Each line is: a name, the input in hex (or @n:len, the first len bytes of
// the input on line n, counted from 0), what Detect answers (media type and
// extension), then for each limit 0, len(input) and 4096 the detectors of
// every node of the tree, in flatten order, as a hex bit set.

import (
	"encoding/hex"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"testing"
)

type vecInput struct {
	name string
	data string
}

func bits(nodes []*MIME, in []byte, limit uint32) string {
	b := make([]byte, (len(nodes)+7)/8)
	for i, n := range nodes {
		if n.detector(in, limit) {
			b[i/8] |= 1 << (i % 8)
		}
	}
	return hex.EncodeToString(b)
}

// literals is every string literal in the module's tests, which is where the
// detectors' own test inputs live.
func literals(t *testing.T) []string {
	var out []string
	seen := map[string]bool{}
	filepath.WalkDir(".", func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(path, "_test.go") || strings.HasSuffix(path, "vectors_test.go") {
			return err
		}
		f, err := parser.ParseFile(token.NewFileSet(), path, nil, 0)
		if err != nil {
			t.Fatal(err)
		}
		ast.Inspect(f, func(n ast.Node) bool {
			if lit, ok := n.(*ast.BasicLit); ok && lit.Kind == token.STRING {
				if s, err := strconv.Unquote(lit.Value); err == nil && s != "" && !seen[s] {
					seen[s] = true
					out = append(out, s)
				}
			}
			return true
		})
		return nil
	})
	return out
}

var extras = []string{
	"1\n00:00:01,000 --> 00:00:02,000\nHi\n",
	"1\n00:00:02,000 --> 00:00:01,000\nHi\n",
	"1\n0:00:01,000 --> 00:00:02,0000\nHi\n",
	"1\n24:00:01,000 --> 25:00:02,000\nHi\n",
	"1\n00:60:01,000 --> 00:00:02,000\nHi\n",
	"1\n00:00:01,-00 --> 00:00:02,000\nHi\n",
	"1\n00:00:01,-01 --> 00:00:02,000\nHi\n",
	"1\n00:00:01,+01 --> 00:00:01,001\nHi\n",
	"1\n00:00:01,+01 --> 00:00:01,009\nHi\n",
	"1\r\n00:00:01,000 --> 00:00:02,000\r\nHi\r\n",
	"1\n00:00:01,000 --> 00:00:02,000\n",
	"1\n1:00:01,000 --> 1:00:02,000\nHi\n",
	"WEBVTT", "WEBVTT\n", "\xef\xbb\xbfWEBVTT", "\xef\xbb\xbfWEBVTT\tx", "WEBVTTx",
	"0 HEAD\n1 GEDC\n", "\xef\xbb\xbf  0 HEAD\n1 SOUR\n1 GEDC", "0 HEAD\n1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n1 GEDC",
	"From: a\nTo: b\n", "Message-id: x\nreturn-path: y\n",
	`{"a":1}`, `[1,2,3]`, `{"a":1}` + "\n" + `{"b":2}`, "[1]\n[2]\n", "1\n2\n",
	`{"type":"FeatureCollection","features":[]}`, `{"log":{"version":"1.2","entries":[]}}`,
	`{"asset":{"version":"2.0"}}`, `{"bomFormat":"CycloneDX","specVersion":"1.4"}`,
	`<svg xmlns="http://www.w3.org/2000/svg"></svg>`, `<!-- c --><svg width="1" xmlns="http://www.w3.org/2000/svg">`,
	`<?xml version="1.0"?><svg>`, `<?xml encoding="x"?><svg>`,
	"a,b\nc,d\ne,f\n", "a\tb\nc\td\n", "a,b\n\"c\"\"x\",d\n", "a;b\nc;d\n",
	"#!/bin/sh\necho", "#!/usr/bin/env  -S  python3\n", "#! /usr/bin/env lua5.1", "#!/usr/bin/perl -w",
	"<?php echo 1;", "<? x", "BEGIN:VCARD\r\n", "begin:vcalendar\n", "{\\rtf1",
	"<html><body>", "<!DOCTYPE html><meta charset=\"latin1\">", "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><a/>",
	"\xff\xfeh\x00i\x00", "\xfe\xff\x00h\x00i", "caf\xe9", "caf\xc3\xa9", "\x00\x01\x02",
	"P1\n2 2\n0 1\n1 0\n", "P5 2 2 255\n", "P7\nWIDTH 1\n", "P3\n# c\n1 1\n255\n",
}

func TestWriteVectors(t *testing.T) {
	nodes := root.flatten()
	var inputs []vecInput
	for _, tc := range testcases {
		inputs = append(inputs, vecInput{"case " + tc.name, tc.data})
	}
	for i, s := range literals(t) {
		inputs = append(inputs, vecInput{fmt.Sprintf("literal %d", i), s})
	}
	for i, s := range extras {
		inputs = append(inputs, vecInput{fmt.Sprintf("extra %d", i), s})
	}
	if dir := os.Getenv("VEC_DIR"); dir != "" {
		var paths []string
		filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
			if err == nil && d.Type().IsRegular() {
				paths = append(paths, path)
			}
			return nil
		})
		sort.Strings(paths)
		for _, p := range paths {
			f, err := os.Open(p)
			if err != nil {
				continue
			}
			buf := make([]byte, 4096)
			n, _ := f.Read(buf)
			for n < len(buf) {
				m, err := f.Read(buf[n:])
				n += m
				if err != nil || m == 0 {
					break
				}
			}
			f.Close()
			inputs = append(inputs, vecInput{"file " + p, string(buf[:n])})
		}
	}

	var b strings.Builder
	line := func(name, enc string, in []byte) {
		m := Detect(in)
		fmt.Fprintf(&b, "%s\t%s\t%s\t%s\t%s\t%s\t%s\n", strings.ReplaceAll(name, "\t", " "), enc, m.String(), m.Extension(),
			bits(nodes, in, 0), bits(nodes, in, uint32(len(in))), bits(nodes, in, 4096))
	}
	n := 0
	for _, in := range inputs {
		data := []byte(in.data)
		if len(data) > 4096 {
			data = data[:4096]
		}
		line(in.name, hex.EncodeToString(data), data)
		base := n
		n++
		// Prefixes: every length up to 48, then 24 lengths spread over the
		// rest, which is where bounds checks go wrong.
		var cuts []int
		for l := 0; l < len(data) && l <= 48; l++ {
			cuts = append(cuts, l)
		}
		if len(data) > 49 {
			for k := 1; k <= 24; k++ {
				if c := 48 + (len(data)-48)*k/25; c > cuts[len(cuts)-1] {
					cuts = append(cuts, c)
				}
			}
		}
		for _, c := range cuts {
			line(in.name+" cut", fmt.Sprintf("@%d:%d", base, c), data[:c])
			n++
		}
	}
	var hier strings.Builder
	for _, m := range nodes {
		fmt.Fprintf(&hier, "%s %s\n", m.mime, m.extension)
	}
	if err := os.WriteFile(os.Getenv("VEC_OUT"), []byte(b.String()), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(os.Getenv("VEC_OUT")+".nodes", []byte(hier.String()), 0o644); err != nil {
		t.Fatal(err)
	}
	t.Logf("%d inputs, %d lines", len(inputs), n)
}
