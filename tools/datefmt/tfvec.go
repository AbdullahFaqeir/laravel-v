// tfvec writes laravel/validation/rule/testdata/date_formats.txt from Go's
// time.Parse and Time.Format. Run it with TZ=UTC: go run . <file>.
package main

import (
	"bufio"
	"encoding/hex"
	"fmt"
	"math/rand"
	"os"
	"time"
)

var layouts = []string{
	time.Layout, time.ANSIC, time.UnixDate, time.RubyDate, time.RFC822, time.RFC822Z, time.RFC850,
	time.RFC1123, time.RFC1123Z, time.RFC3339, time.RFC3339Nano, time.Kitchen, time.Stamp, time.StampMilli,
	time.StampMicro, time.StampNano, time.DateTime, time.DateOnly, time.TimeOnly,
	"02/01/2006", "2/1/2006", "1/2/06", "2006-01-02 15:04", "2006-01-02T15:04:05Z0700", "2006-01-02T15:04:05Z07",
	"2006-01-02T15:04:05-07:00:00", "2006-01-02T15:04:05Z07:00:00", "2006-01-02T15:04:05-070000",
	"2006-01-02T15:04:05Z070000", "2006-01-02 15:04:05 -07", "2006-01-02 MST", "2006-01-02 15:04 MST -0700",
	"January 2, 2006", "Monday, January 2, 2006", "Mon Jan 2", "__2 2006", "002 2006", "2006 002", "2006-002",
	"Jan _2 2006", "_2/01/2006", "03:04:05 PM", "3:04 pm", "15:04:05.000", "15:04:05.999", "15:04:05,000",
	"15:04:05,999999", "15:04:05.0000000000", "15:04:05.000000000000", ".000", "05.9", "2006", "06", "Jan", "January",
	"Mon", "Monday", "MST", "Z07:00", "-07", "-0700", "15", "3", "03PM", "_2006", "2006-01-02_2006", "Month 1",
	"Jan2", "January 2006", "2006/1/2", "2006-1-2 3:4:5", "2 Jan 2006 15:04:05.000 MST", "Mon, _2 Jan 2006",
	"2006-01-02T15:04:05.999999999Z", "x2006", "", " 2006 ", "2006  01", "1 2", "02-Jan-06", "Jan 02 2006 15:04 -07:00",
	"2006-01-02 15:04:05.000000 -0700 MST", "pm", "PM", "15:04 Z07", "2006-01-02T15:04:05.9Z07:00",
}

var named = []*time.Location{time.UTC, time.FixedZone("", 3600), time.FixedZone("", -5*3600),
	time.FixedZone("", 5*3600+1800), time.FixedZone("", -(3*3600 + 30*60 + 15)), time.FixedZone("PST", -8*3600),
	time.FixedZone("CEST", 2*3600), time.FixedZone("GMT+3", 3*3600), time.FixedZone("GMT-11", -11*3600), time.FixedZone("GMT+23", 23*3600), time.FixedZone("ChST", 10*3600),
	time.FixedZone("WITA", 8*3600), time.FixedZone("+03", 3*3600), time.FixedZone("ABCDE", 0)}

var extra = []string{"", " ", "2024-02-29", "2023-02-29", "2024-13-01", "2024-00-10", "0000-01-01", "9999-12-31",
	"29/02/2024", "29/02/2023", "1/02/2024", "01/02/2024", "2024-01-01T00:00:00Z", "2024-01-01T00:00:00+00:00",
	"2024-01-01T00:00:00-00:00", "2024-01-01T24:00:00Z", "2024-01-01T23:59:60Z", "2024-01-01T00:00:00.5Z",
	"2024-01-01T00:00:00,5Z", "2024-01-01T00:00:00+24:00", "2024-01-01T00:00:00+23:59", "3:04PM", "12:00AM",
	"12:00PM", "0:00PM", "13:00PM", "Jan  2", "Jan 2", "jan 02", "JAN 02", "Mon Jan  2 15:04:05 2006",
	"Tue Jan  2 15:04:05 2006", "366 2024", "366 2023", "060 2024", " 60 2024", "60 2024", "+5", "-5", "1e3", "١٢",
	"2024-01-01 UTC", "2024-01-01 GMT+3", "2024-01-01 GMT+24", "2024-01-01 GMT", "2024-01-01 EST", "2024-01-01 ESTT",
	"2024-01-01 ChST", "2024-01-01 +03", "2024-01-01 Z", "\xff", "2024-01-01\x00",
	"0000-01-01 GMT-5", "9999-12-31 GMT+23", "Sat Jan  1 00:00:00 GMT-5 0000", "Fri Dec 31 23:00:00 GMT+3 9999",
	"2024-01-01 00:00 GMT-1 -0100", "2024-01-01 00:00 PST -0800", "2024-01-01 00:00 UTC +0300", "2024-01-01 00:00 XYZ +0000"}

func hx(s string) string { return hex.EncodeToString([]byte(s)) }

func main() {
	f, _ := os.Create(os.Args[1])
	defer f.Close()
	w := bufio.NewWriter(f)
	defer w.Flush()
	r := rand.New(rand.NewSource(1027))
	check := func(layout, value string) {
		t, err := time.Parse(layout, value)
		ok := err == nil && t.Format(layout) == value
		v := 0
		if ok {
			v = 1
		}
		fmt.Fprintf(w, "%s\t%s\t%d\n", hx(layout), hx(value), v)
	}
	mutate := func(s string) string {
		if s == "" {
			return " "
		}
		b := []byte(s)
		i := r.Intn(len(b))
		switch r.Intn(6) {
		case 0:
			b[i] = "0123456789 -:.,+ZTaAmMpP"[r.Intn(24)]
		case 1:
			b = append(b[:i], b[i+1:]...)
		case 2:
			b = append(b[:i], append([]byte{"0 9.,"[r.Intn(5)]}, b[i:]...)...)
		case 3:
			if b[i] >= 'a' && b[i] <= 'z' {
				b[i] -= 32
			} else if b[i] >= 'A' && b[i] <= 'Z' {
				b[i] += 32
			}
		case 4:
			b = b[:i]
		case 5:
			b = append(b, " x"[r.Intn(2)])
		}
		return string(b)
	}
	for _, layout := range layouts {
		for _, v := range extra {
			check(layout, v)
		}
		for k := 0; k < 110; k++ {
			sec := r.Int63n(253402300799+62135596800) - 62135596800
			t := time.Unix(sec, r.Int63n(1e9)).In(named[r.Intn(len(named))])
			if r.Intn(4) == 0 {
				t = t.Truncate(time.Second)
			}
			if r.Intn(4) == 0 {
				t = t.Truncate(time.Millisecond)
			}
			s := t.Format(layout)
			check(layout, s)
			check(layout, mutate(s))
			check(layout, mutate(mutate(s)))
			other := layouts[r.Intn(len(layouts))]
			check(other, s)
		}
	}
}
