package main

import (
	"encoding/hex"
	"fmt"
	"math/rand"
	"net/http"
)

func main() {
	seeds := []string{
		"", " ", "<!DOCTYPE HTML>", "  <html>", "<HTML", "<head ", "<script>", "<iframe>", "<h1>", "<div>", "<font>",
		"<table>", "<a href>", "<style>", "<title>", "<b>", "<body>", "<br>", "<p>", "<!-->", "<!--", "<pre>",
		"\n\t<?xml version", "<?xml", "%PDF-1.7", "%!PS-Adobe-3.0", "\xFE\xFF\x00\x00", "\xFF\xFE\x00\x00", "\xEF\xBB\xBF\x00",
		"\xEF\xBB\xBFhello", "\x00\x00\x01\x00", "\x00\x00\x02\x00", "BMxx", "GIF87a", "GIF89a", "RIFF\x00\x00\x00\x00WEBPVP8 ",
		"\x89PNG\x0D\x0A\x1A\x0A", "\xFF\xD8\xFF\xE0", "FORM\x00\x00\x00\x00AIFF", "ID3\x03", "OggS\x00", "MThd\x00\x00\x00\x06",
		"RIFF\x00\x00\x00\x00AVI ", "RIFF\x00\x00\x00\x00WAVE", "\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp41isom",
		"\x00\x00\x00\x14ftypisom\x00\x00\x00\x00mp41", "\x00\x00\x00\x10ftypmp4x\x00\x00\x00\x00",
		"\x1A\x45\xDF\xA3", "\x00\x01\x00\x00", "OTTO", "ttcf", "wOFF", "wOF2", "\x1F\x8B\x08", "PK\x03\x04",
		"Rar!\x1A\x07\x00", "Rar!\x1A\x07\x01\x00", "\x00asm", "hello world", "name\nTaylor\n", "a\x01b", "a\x1bb", "a\x0Bb", "\x80\x81",
		string(make([]byte, 34)) + "LP", "<HTML" , "<html\x00",
	}
	r := rand.New(rand.NewSource(1))
	for i := 0; i < 400; i++ {
		n := r.Intn(40)
		b := make([]byte, n)
		for j := range b {
			if r.Intn(3) == 0 {
				b[j] = byte(r.Intn(256))
			} else {
				b[j] = byte(32 + r.Intn(95))
			}
		}
		seeds = append(seeds, string(b))
	}
	long := make([]byte, 700)
	for i := range long { long[i] = 'a' }
	long[600] = 1
	seeds = append(seeds, string(long))
	for _, s := range seeds {
		fmt.Printf("%s\t%s\n", hex.EncodeToString([]byte(s)), http.DetectContentType([]byte(s)))
	}
}
