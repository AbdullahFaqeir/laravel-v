# Helpers

- [Introduction](#introduction)
- [Strings](#strings)
- [Numbers](#numbers)
- [Dates and Times](#dates-and-times)
    - [The Application's Clock](#the-applications-clock)
    - [Calendar Helpers](#calendar-helpers)
    - [Civil Dates](#civil-dates)
- [Exact Decimals](#exact-decimals)
- [Lotteries](#lotteries)
- [Inspiring Quotes](#inspiring-quotes)

<a name="introduction"></a>
## Introduction

Laravel for V includes the helpers of Laravel's `Str`, `Number` and
Carbon, as small modules: `laravel.str`, `laravel.number`, `laravel.date`,
`laravel.numeric` and `laravel.lottery`. String helpers count characters,
not bytes.

<a name="strings"></a>
## Strings

```v
str.slug('Laravel for V Framework')           // laravel-for-v-framework
str.title('a nice title uses the correct case') // A Nice Title Uses The Correct Case
str.headline('steve_jobs')                    // Steve Jobs
str.snake('fooBar')                           // foo_bar
str.camel('foo_bar')                          // fooBar
str.studly('foo_bar')                         // FooBar
str.kebab('fooBar')                           // foo-bar
str.plural('car')                             // cars
str.plural('child', 2)                        // children
str.singular('cars')                          // car
str.limit('The quick brown fox jumps', 20)    // The quick brown fox...
str.words('Perfectly balanced, as all things should be.', 3) // Perfectly balanced, as...
str.squish('  laravel    framework  ')        // laravel framework
str.after('This is my name', 'This is')       //  my name
str.before('This is my name', 'my name')      // This is
str.between('This is my name', 'This', 'name') //  is my
str.start('this/string', '/')                 // /this/string
str.finish('this/string', '/')                // this/string/
str.mask('taylor@example.com', `*`, 3)        // tay***************
str.word_count('Hello, world!')               // 2
```

Also `after_last`, `before_last`, `between_first`, `take`, `replace_last`,
`replace_start`, `replace_end`, `swap`, `resembles`, `excerpt`,
`word_wrap`, `pad_start`, `pad_end`, `pad_both`, `deduplicate`, `digits`,
`split_upper`, `ascii`, `upper_first` and `lower_first`.

Random values:

```v
token := str.random(40)
password := str.password(32)
id := str.uuid()   // version 4
ordered := str.uuid7()
sortable := str.ulid()
```

Plurals follow go-pluralize, the library the Go port uses, word for word.

<a name="numbers"></a>
## Numbers

```v
number.format(1234567)          // 1,234,567
number.format(-1234.5, 2)       // -1,234.50
number.currency(1999.5, 'USD')  // $1,999.50
number.cents(199950, 'EUR')     // €1,999.50
number.file_size(1536)          // 1.5 KB
number.abbreviate(1000000)      // 1M
number.percentage(10)           // 10%
number.ordinal(21)              // 21st
```

<a name="dates-and-times"></a>
## Dates and Times

<a name="the-applications-clock"></a>
### The Application's Clock

Read the time through the application's clock, which tests can stop and
move:

```v
now := date.now(r)
today := date.today(r)
```

```v
client.freeze()                      // the clock stops
client.travel(5 * time.minute)       // and moves
client.travel_to(time.parse('2026-01-01 00:00:00')!)
client.travel_back()
```

The database's `where_past` and its relatives, signed URL expiry,
the cache's lifetimes and rate limits all read the same clock.

<a name="calendar-helpers"></a>
### Calendar Helpers

```v
date.is_past(r, t)
date.is_future(r, t)
date.is_today(r, t)
date.is_weekend(t)
date.is_same_day(a, b)
date.start_of_day(t)
date.end_of_day(t)
date.start_of_week(t)
date.first_of_month(t)
date.last_of_month(t)
date.add_months(t, 1)
date.diff_in_days(a, b)
date.for_humans(r, t)                    // 3 minutes ago
date.compact_for_humans(r, t)            // 3m ago
date.duration_for_humans(2 * time.hour)  // 2 hours
```

V's times carry no zone, so these read a time's calendar in UTC;
`date.zoned(t, loc)` gives a zone's wall clock to work on, and
`date.to_utc` turns it back. `date.strftime` formats in any IANA zone.

<a name="civil-dates"></a>
### Civil Dates

`date.Date` is a calendar date without a time, stored as a `date` column:

```v
due := date.parse('2026-03-31')!
today := date.today(r)
```

<a name="exact-decimals"></a>
## Exact Decimals

`numeric.Decimal` keeps every digit, for money and other exact values, and
is stored as a `decimal` column:

```v
price := numeric.parse('19.99')!
```

<a name="lotteries"></a>
## Lotteries

A lottery decides by chance, such as sampling 1 request in 100:

```v
if lottery.odds(1, 100).draw(r) {
	// ...
}
```

Tests decide draws with `Setup.lottery`: `lottery.always_win`,
`lottery.always_lose` or `lottery.fix(true, false)`.

<a name="inspiring-quotes"></a>
## Inspiring Quotes

```v
println(inspiring.quote())
```

The starter's `inspire` command prints one.
