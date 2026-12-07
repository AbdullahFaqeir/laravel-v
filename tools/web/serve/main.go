// Vectors for the V port's serve_content: Go's http.ServeContent, behind
// the Go port's web.serveContent, which drops range and conditional
// headers on a method other than GET and HEAD. Names have extensions in
// Go's built-in table, or none: the rest depend on the system's database.
package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math/rand"
	"net/http"
	"net/http/httptest"
	"regexp"
	"strings"
	"time"
)

type Case struct {
	Method  string            `json:"method"`
	Name    string            `json:"name"`
	Content string            `json:"content"`
	Request map[string]string `json:"request"`
	Preset  map[string]string `json:"preset"`
	Status  int               `json:"status"`
	Header  map[string]string `json:"header"`
	Body    string            `json:"body"`
}

func main() {
	mod := time.Date(2026, 3, 4, 5, 6, 7, 0, time.UTC)
	dates := []string{"", mod.Format(http.TimeFormat), mod.Add(-time.Hour).Format(http.TimeFormat), mod.Add(time.Hour).Format(http.TimeFormat), "Wednesday, 04-Mar-26 05:06:07 GMT", "Wed Mar  4 05:06:07 2026", "garbage"}
	ranges := []string{"", "bytes=0-0", "bytes=2-4", "bytes=-3", "bytes=5-", "bytes=0-1,4-5", "bytes=8-20", "bytes=20-", "bytes=-0", "bytes=abc", "items=0-1", "bytes=4-2", "bytes= 1 - 2 ", "bytes=0-100,-5", "bytes=,1-2", "bytes=-20", "bytes=20-30,40-", "bytes=1-2,", "bytes=-", "bytes=+1-2", "bytes=1-+2", "bytes=0-0,2-2,4-4"}
	etags := []string{"", "*", `"abc"`, `W/"abc"`, `"x", "abc"`, `"x"`, `bad`, ` , "abc"`}
	presetEtags := []string{"", `"abc"`, `W/"abc"`}
	names := []string{"report.txt", "blob", "a.json", "page.html", "empty"}
	contents := map[string]string{"report.txt": "0123456789", "blob": "<html><body>hi", "a.json": `{"a":1}`, "page.html": "<p>x</p>", "empty": ""}
	methods := []string{"GET", "GET", "GET", "HEAD", "POST"}
	r := rand.New(rand.NewSource(7))
	pick := func(list []string) string { return list[r.Intn(len(list))] }
	boundary := regexp.MustCompile(`[0-9a-f]{60}`)
	var out []Case
	for i := 0; i < 1500; i++ {
		c := Case{Method: pick(methods), Name: pick(names), Request: map[string]string{}, Preset: map[string]string{}}
		c.Content = contents[c.Name]
		if v := pick(ranges); v != "" && r.Intn(3) > 0 {
			c.Request["Range"] = v
		}
		if r.Intn(5) == 0 {
			if v := pick(etags); v != "" {
				c.Request["If-Match"] = v
			}
		}
		if r.Intn(5) == 0 {
			if v := pick(etags); v != "" {
				c.Request["If-None-Match"] = v
			}
		}
		if r.Intn(5) == 0 {
			if v := pick(dates); v != "" {
				c.Request["If-Modified-Since"] = v
			}
		}
		if r.Intn(6) == 0 {
			if v := pick(dates); v != "" {
				c.Request["If-Unmodified-Since"] = v
			}
		}
		if r.Intn(5) == 0 {
			v := pick(append(append([]string{}, dates...), etags...))
			if v != "" {
				c.Request["If-Range"] = v
			}
		}
		if v := pick(presetEtags); v != "" {
			c.Preset["Etag"] = v
		}
		if r.Intn(6) == 0 {
			c.Preset["Content-Type"] = "application/x-custom"
		}
		if r.Intn(8) == 0 {
			c.Preset["Content-Encoding"] = "gzip"
		}
		if r.Intn(8) == 0 {
			c.Preset["Cache-Control"] = "max-age=60"
		}
		req := httptest.NewRequest(c.Method, "/", nil)
		for k, v := range c.Request {
			req.Header.Set(k, v)
		}
		if c.Method != http.MethodGet && c.Method != http.MethodHead {
			req = req.Clone(req.Context())
			for _, name := range []string{"Range", "If-Range", "If-Match", "If-None-Match", "If-Modified-Since", "If-Unmodified-Since"} {
				req.Header.Del(name)
			}
		}
		rec := httptest.NewRecorder()
		for k, v := range c.Preset {
			rec.Header().Set(k, v)
		}
		http.ServeContent(rec, req, c.Name, mod, bytes.NewReader([]byte(c.Content)))
		c.Status = rec.Code
		c.Header = map[string]string{}
		for _, k := range []string{"Content-Type", "Content-Length", "Content-Range", "Accept-Ranges", "Last-Modified", "X-Content-Type-Options", "Etag", "Content-Encoding", "Cache-Control"} {
			if v := rec.Header().Get(k); v != "" {
				c.Header[k] = boundary.ReplaceAllString(v, "BOUNDARY")
			}
		}
		c.Body = boundary.ReplaceAllString(rec.Body.String(), "BOUNDARY")
		out = append(out, c)
	}
	enc := json.NewEncoder(&strings.Builder{})
	_ = enc
	b, _ := json.Marshal(out)
	fmt.Println(string(b))
}
