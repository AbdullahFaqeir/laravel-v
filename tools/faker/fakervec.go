package main

import (
	"fmt"
	"strings"
	"time"

	"fv/date"
	"fv/factory"
)

func main() {
	clock := func() time.Time { return time.Date(2026, 11, 12, 10, 30, 15, 500, time.UTC) }
	for _, seed := range []uint64{1, 7, 20261205} {
		f := &factory.Faker{Seed: seed, Clock: clock}
		p := func(method string, v any) { fmt.Printf("%d\t%s\t%s\n", seed, method, strings.ReplaceAll(fmt.Sprint(v), "\n", "\\n")) }
		for i := 0; i < 3; i++ {
			p("name", f.Name())
			p("first_name", f.FirstName())
			p("last_name", f.LastName())
			p("user_name", f.UserName())
			p("email", f.Email())
			p("word", f.Word())
			p("words", f.Words(5))
			p("slug", f.Slug())
			p("sentence", f.Sentence())
			p("paragraph", f.Paragraph())
			p("paragraphs", f.Paragraphs(2))
			p("number", f.Number(-50, 50))
			p("decimal", f.Decimal(1, 999, 2))
			p("float", fmt.Sprintf("%.17g", f.Float(0, 5)))
			p("boolean", f.Boolean(25))
			p("pick", factory.Pick(f, "a", "b", "c", "d"))
			p("past", f.Past(48*time.Hour).UTC().Format(time.RFC3339))
			p("future", f.Future(30*time.Minute).UTC().Format(time.RFC3339))
			p("between", f.Between(time.Unix(1700000000, 0).UTC(), time.Unix(1800000000, 0).UTC()).UTC().Format(time.RFC3339))
			p("past_date", f.PastDate(400*24*time.Hour).String())
			p("future_date", f.FutureDate(10*24*time.Hour).String())
			p("date_between", f.DateBetween(date.Of(time.Unix(1700000000, 0).UTC()), date.Of(time.Unix(1710000000, 0).UTC())).String())
			p("company", f.Company())
			p("city", f.City())
			p("state", f.State())
			p("postal_code", f.PostalCode())
			p("country", f.Country())
			p("country_code", f.CountryCode())
			p("street_address", f.StreetAddress())
			p("phone_number", f.PhoneNumber())
			p("url", f.URL())
			p("ipv4", f.IPv4())
			p("ipv6", f.IPv6())
			p("uuid", f.UUID())
			p("ulid", f.ULID())
			p("alphanumeric", f.Alphanumeric(12))
			u := f.Unique()
			p("unique_name", u.Name())
			p("unique_email", u.Email())
			p("unique_word", u.Word())
			p("unique_slug", u.Slug())
			p("unique_number", u.Number(1, 5))
			p("unique_alphanumeric", u.Alphanumeric(3))
		}
		// Exhausting a small set forces the numbered variants.
		w := &factory.Faker{Seed: seed}
		for i := 0; i < 160; i++ {
			p("many_words", w.Unique().Word())
		}
		for i := 0; i < 6; i++ {
			p("many_numbers", w.Unique().Number(1, 6))
		}
	}
}
