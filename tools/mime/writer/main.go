package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math/rand"
	"mime"
	"mime/quotedprintable"
	"os"
)

type qpCase struct {
	In  []byte `json:"in"`
	Out []byte `json:"out"`
}
type fmtCase struct {
	Type   string            `json:"type"`
	Params map[string][]byte  `json:"params"`
	Out    []byte            `json:"out"`
}

func main() {
	r := rand.New(rand.NewSource(7))
	alphabet := []string{"a", "b", " ", "\t", "\r", "\n", "\r\n", "=", "é", "✓", "~", "!", "\x00", "\x7f", "\xff", "z", "0", "-", ".", "_"}
	var qps []qpCase
	fixed := []string{"", "Thanks\n\nAcme", "a \nb\t\r\nc ", "line with trailing space ", "=", "é", strings100("x", 75), strings100("x", 76), strings100("x", 77), strings100("x", 150), strings100("é", 40), strings100("a ", 50)}
	for _, s := range fixed {
		qps = append(qps, qpCase{In: []byte(s)})
	}
	for i := 0; i < 3000; i++ {
		n := r.Intn(200)
		var b bytes.Buffer
		for j := 0; j < n; j++ {
			if r.Intn(3) == 0 {
				b.WriteString(alphabet[r.Intn(len(alphabet))])
			} else {
				b.WriteByte(byte('a' + r.Intn(26)))
			}
		}
		qps = append(qps, qpCase{In: b.Bytes()})
	}
	for i := range qps {
		var out bytes.Buffer
		w := quotedprintable.NewWriter(&out)
		w.Write(qps[i].In)
		w.Close()
		qps[i].Out = out.Bytes()
	}
	types := []string{"text/plain", "TEXT/CSV", "attachment", "inline", "multipart/mixed", "bad type", "a/b/c", "x/", "/y", "application/pdf"}
	values := []string{"", "report.csv", "Invoice.pdf", "March 2026, final.pdf", "Résumé.pdf", "a\"b\\c", "utf-8", "tab\there", "x*y'z%", "日本.txt", "semi;colon", "=?", "\x00"}
	keys := []string{"name", "filename", "charset", "Boundary", "bad key", "", "Name"}
	var fmts []fmtCase
	for i := 0; i < 2000; i++ {
		p := map[string]string{}
		pb := map[string][]byte{}
		for k := r.Intn(3); k > 0; k-- {
			key, value := keys[r.Intn(len(keys))], values[r.Intn(len(values))]
			p[key] = value
			pb[key] = []byte(value)
		}
		t := types[r.Intn(len(types))]
		fmts = append(fmts, fmtCase{Type: t, Params: pb, Out: []byte(mime.FormatMediaType(t, p))})
	}
	exts := []string{".csv", ".CSV", ".Pdf", ".png", ".txt", ".html", ".json", ".mp4", ".svg", ".ics", ".WEBP", ".docx", ""}
	byExt := map[string]string{}
	for _, e := range exts {
		byExt[e] = mime.TypeByExtension(e)
	}
	json.NewEncoder(os.Stdout).Encode(map[string]any{"qp": qps, "format": fmts, "ext": byExt})
	_ = fmt.Sprint
}

func strings100(s string, n int) string {
	var b bytes.Buffer
	for i := 0; i < n; i++ {
		b.WriteString(s)
	}
	return b.String()
}
