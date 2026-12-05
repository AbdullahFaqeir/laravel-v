// slogvec runs the cases of cases.py through Go's log/slog and prints, for
// each, the bytes the handler wrote in hex, one case a line.
//
//	python3 cases.py > cases.json && go run slogvec.go cases.json > expected.txt
package main

import (
	"bytes"
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"math"
	"os"
	"strconv"
	"strings"
	"time"
)

type attrSpec struct {
	K string          `json:"k"`
	T string          `json:"t"`
	V json.RawMessage `json:"v"`
}

type op struct {
	Op    string     `json:"op"`
	Attrs []attrSpec `json:"attrs"`
	Name  string     `json:"name"`
	Level int        `json:"level"`
	Msg   string     `json:"msg"`
	Time  *string    `json:"time"`
}

type testCase struct {
	JSON    bool   `json:"json"`
	Level   *int   `json:"level"`
	Replace string `json:"replace"`
	Ops     []op   `json:"ops"`
}

func unhex(s string) string {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return string(b)
}

func str(raw json.RawMessage) string {
	var s string
	if err := json.Unmarshal(raw, &s); err != nil {
		panic(err)
	}
	return s
}

func attr(a attrSpec) slog.Attr {
	k := unhex(a.K)
	switch a.T {
	case "s":
		return slog.String(k, unhex(str(a.V)))
	case "e":
		return slog.Any(k, errors.New(unhex(str(a.V))))
	case "x":
		return slog.Any(k, []byte(unhex(str(a.V))))
	case "i":
		n, _ := strconv.ParseInt(str(a.V), 10, 64)
		return slog.Int64(k, n)
	case "u":
		n, _ := strconv.ParseUint(str(a.V), 10, 64)
		return slog.Uint64(k, n)
	case "f":
		bits, _ := strconv.ParseUint(str(a.V), 16, 64)
		return slog.Float64(k, math.Float64frombits(bits))
	case "b":
		var b bool
		json.Unmarshal(a.V, &b)
		return slog.Bool(k, b)
	case "d":
		n, _ := strconv.ParseInt(str(a.V), 10, 64)
		return slog.Duration(k, time.Duration(n))
	case "t":
		n, _ := strconv.ParseInt(str(a.V), 10, 64)
		return slog.Time(k, time.Unix(0, n).UTC())
	case "n":
		return slog.Any(k, nil)
	case "g":
		var inner []attrSpec
		json.Unmarshal(a.V, &inner)
		var attrs []any
		for _, x := range inner {
			attrs = append(attrs, attr(x))
		}
		return slog.Group(k, attrs...)
	}
	panic(a.T)
}

func replacer(name string) func([]string, slog.Attr) slog.Attr {
	switch name {
	case "laravel":
		return func(groups []string, attr slog.Attr) slog.Attr {
			if len(groups) > 0 {
				return attr
			}
			switch attr.Key {
			case slog.TimeKey:
				if attr.Value.Kind() == slog.KindTime {
					return slog.Time(slog.TimeKey, attr.Value.Time().UTC())
				}
			case slog.LevelKey:
				if level, ok := attr.Value.Any().(slog.Level); ok {
					names := "error"
					switch {
					case level < slog.LevelInfo:
						names = "debug"
					case level < slog.LevelWarn:
						names = "info"
					case level < slog.LevelError:
						names = "warning"
					}
					return slog.String(slog.LevelKey, names)
				}
			case slog.MessageKey:
				attr.Key = "message"
			}
			return attr
		}
	case "upper":
		return func(groups []string, attr slog.Attr) slog.Attr {
			attr.Key = strings.Join(groups, ">") + ":" + strings.ToUpper(attr.Key)
			return attr
		}
	case "drop":
		return func(groups []string, attr slog.Attr) slog.Attr {
			if attr.Key == "drop" || attr.Key == slog.TimeKey {
				return slog.Attr{}
			}
			return attr
		}
	}
	return nil
}

func main() {
	data, err := os.ReadFile(os.Args[1])
	if err != nil {
		panic(err)
	}
	var cases []testCase
	if err := json.Unmarshal(data, &cases); err != nil {
		panic(err)
	}
	for _, c := range cases {
		var buf bytes.Buffer
		opts := &slog.HandlerOptions{ReplaceAttr: replacer(c.Replace)}
		if c.Level != nil {
			opts.Level = slog.Level(*c.Level)
		}
		var h slog.Handler
		if c.JSON {
			h = slog.NewJSONHandler(&buf, opts)
		} else {
			h = slog.NewTextHandler(&buf, opts)
		}
		for _, o := range c.Ops {
			switch o.Op {
			case "attrs":
				var attrs []slog.Attr
				for _, a := range o.Attrs {
					attrs = append(attrs, attr(a))
				}
				h = h.WithAttrs(attrs)
			case "group":
				h = h.WithGroup(unhex(o.Name))
			case "log":
				if !h.Enabled(context.Background(), slog.Level(o.Level)) {
					buf.WriteString("<disabled>\n")
					continue
				}
				var t time.Time
				if o.Time != nil {
					n, _ := strconv.ParseInt(*o.Time, 10, 64)
					if n != 0 {
						t = time.Unix(0, n).UTC()
					}
				}
				r := slog.NewRecord(t, slog.Level(o.Level), unhex(o.Msg), 0)
				for _, a := range o.Attrs {
					r.AddAttrs(attr(a))
				}
				if err := h.Handle(context.Background(), r); err != nil {
					fmt.Fprintf(&buf, "<error %v>\n", err)
				}
			}
		}
		fmt.Println(hex.EncodeToString(buf.Bytes()))
	}
}
