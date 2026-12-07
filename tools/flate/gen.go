package main

import (
	"bytes"
	"compress/flate"
	"compress/gzip"
	"encoding/hex"
	"fmt"
	"io"
	"math/rand"
	"os"
)

// Writes cases: input-hex \t output-hex-or-ERR:msg
func main() {
	rng := rand.New(rand.NewSource(7))
	out, _ := os.Create(os.Args[1])
	defer out.Close()
	emit := func(comp []byte, raw bool) {
		var r io.Reader
		var err error
		if raw {
			r = flate.NewReader(bytes.NewReader(comp))
		} else {
			r, err = gzip.NewReader(bytes.NewReader(comp))
		}
		var res []byte
		if err == nil {
			res, err = io.ReadAll(r)
		}
		kind := "gzip"
		if raw {
			kind = "flate"
		}
		if err != nil {
			fmt.Fprintf(out, "%s\t%s\tERR:%s\n", kind, hex.EncodeToString(comp), err.Error())
		} else {
			fmt.Fprintf(out, "%s\t%s\t%s\n", kind, hex.EncodeToString(comp), hex.EncodeToString(res))
		}
	}
	texts := [][]byte{[]byte(""), []byte("hello, world"), bytes.Repeat([]byte("abcabcabd"), 5000)}
	for i := 0; i < 16; i++ {
		n := rng.Intn(70000)
		b := make([]byte, n)
		mode := rng.Intn(3)
		for j := range b {
			switch mode {
			case 0:
				b[j] = byte(rng.Intn(256))
			case 1:
				b[j] = "abcdefgh"[rng.Intn(8)]
			default:
				b[j] = byte(j % 251)
			}
		}
		texts = append(texts, b)
	}
	for i, t := range texts {
		for _, level := range []int{flate.NoCompression, flate.BestSpeed, flate.DefaultCompression, flate.BestCompression, flate.HuffmanOnly} {
			var buf bytes.Buffer
			w, _ := gzip.NewWriterLevel(&buf, level)
			if i%3 == 0 {
				w.Name = "file.txt"
				w.Comment = "c\xe9"
			}
			w.Write(t)
			w.Close()
			emit(buf.Bytes(), false)
			var fb bytes.Buffer
			fw, _ := flate.NewWriter(&fb, level)
			fw.Write(t)
			fw.Close()
			emit(fb.Bytes(), true)
			// Corruptions: truncation and flipped bytes.
			gz := buf.Bytes()
			if len(gz) > 20 {
				emit(gz[:len(gz)-3], false)
				c := append([]byte{}, gz...)
				c[len(c)/2] ^= 0x55
				emit(c, false)
				c2 := append([]byte{}, gz...)
				c2[len(c2)-6] ^= 1
				emit(c2, false)
				fc := append([]byte{}, fb.Bytes()...)
				if len(fc) > 4 {
					fc[len(fc)/3] ^= 0xff
					emit(fc, true)
				}
			}
		}
	}
	// Two members, header errors, empty input.
	var a, b bytes.Buffer
	w := gzip.NewWriter(&a); w.Write([]byte("first ")); w.Close()
	w = gzip.NewWriter(&b); w.Write([]byte("second")); w.Close()
	emit(append(a.Bytes(), b.Bytes()...), false)
	emit([]byte{}, false)
	emit([]byte("not gzip at all"), false)
	emit([]byte{0x1f, 0x8b, 8}, false)
	emit(append(a.Bytes(), 0x1f), false)
	emit([]byte{0x1f, 0x8b, 8, 2, 0, 0, 0, 0, 0, 3, 0, 0}, false)
}
