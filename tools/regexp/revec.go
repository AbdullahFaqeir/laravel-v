// revec writes laravel/regexp/testdata/vectors.txt from Go 1.27's regexp package.
// It runs in a module that holds copies of Go 1.27's unicode and regexp
// packages (gen/unicode27, gen/regexp27): go run . <file> <random count> [small].
package main

import (
	"bufio"
	"encoding/hex"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"math/rand"
	"os"
	"strconv"
	"strings"

	regexp "gen/regexp27"
)

var pool = []string{
	"", "a", "b", "ab", "abc", "aaa", "aab", "ba", "abab", "xabcx", "K", "k", "K", "S", "s", "ſ",
	"\n", "a\nb", "\na", "a\n", "\n\n", "\xff", "a\xffb", "\xe2\x82", "�", "x y", "123", "1a2", "é", "É",
	"ÉCOLE", "école", "Σσς", "ΣΑΣ", "foo bar", "foo", "_", "αβγ", "日本語", "a.c", "a-c", "{", "{1}", "a{2}",
	"[", "]", "^", "$", "\\", "|", "(", ")", "aB", "AbC", "\t", " ", "a b", "x_y", "0", "-1", "1.5",
	"hello world", "Hello", "HELLO", "q", "ß", "ẞ", "ǅ", "ǆ", "Ǆ", "Ω", "ω", "Ω",
	"à", "\U0001f600", "\x00", "\x7f", "\u0085", " ", "a\r\nb", "xyzzy", "zyzzyva",
}

func hx(s string) string { return hex.EncodeToString([]byte(s)) }

var out *bufio.Writer
var seen = map[string]bool{}

func emit(pattern string, inputs []string) {
	if seen[pattern] {
		return
	}
	seen[pattern] = true
	re, err := regexp.Compile(pattern)
	if err != nil {
		fmt.Fprintf(out, "%s\t%s\t\n", hx(pattern), hx(err.Error()))
		return
	}
	var b strings.Builder
	in := map[string]bool{}
	all := append(append([]string{}, inputs...), pool...)
	for _, s := range all {
		if in[s] {
			continue
		}
		in[s] = true
		if b.Len() > 0 {
			b.WriteByte(',')
		}
		m := "0"
		if re.MatchString(s) {
			m = "1"
		}
		b.WriteString(hx(s) + ":" + m)
	}
	fmt.Fprintf(out, "%s\t-\t%s\n", hx(pattern), b.String())
}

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

var frags = []string{
	"a", "b", "c", "k", "K", "s", "S", ".", "^", "$", "\\b", "\\B", "\\A", "\\z", "(", ")", "(?:", "(?i)", "(?s)", "(?m)",
	"(?U)", "(?i:", "(?-i)", "(?im-s:", "(?P<n>", "(?<x>", "|", "*", "+", "?", "*?", "+?", "??", "{2}", "{1,3}", "{0,}",
	"{,2}", "{2,1}", "{1001}", "[ab]", "[^a]", "[a-c]", "[[:alpha:]]", "[[:^digit:]]", "[\\d\\s]", "[^\\n]", "[a-]",
	"[]a]", "[^]a]", "[\\pL]", "\\d", "\\D", "\\w", "\\W", "\\s", "\\S", "\\pL", "\\PL", "\\p{Greek}", "\\p{^Greek}",
	"\\pN", "\\p{Lu}", "\\p{Any}", "\\p{Assigned}", "\\p{ASCII}", "\\x{212a}", "\\x41", "\\101", "\\0", "\\Q*\\E",
	"\\.", "\\n", "\\t", "é", "Σ", "σ", "ſ", "\\8", "\\q", "\\", "[", "]", "{", "}", "x", "y", "\\x{110000}", "(?",
	"[[:foo:]]", "\\p{Foo}", "a{2}{3}", "**", "\\C", "\\pX", "[z-a]", "\xff", "\\p{Lc}", "\\p{L&}", "\\p{latin}",
	"\\p{Letter}", "\\p{cased_letter}", "\\p{greek_and_coptic}",
}

func random(r *rand.Rand) string {
	n := 1 + r.Intn(7)
	var b strings.Builder
	for i := 0; i < n; i++ {
		b.WriteString(frags[r.Intn(len(frags))])
	}
	return b.String()
}

func main() {
	f, _ := os.Create(os.Args[1])
	defer f.Close()
	out = bufio.NewWriter(f)
	defer out.Flush()

	// Go's own regexp tests: every string literal, as a pattern.
	// GOROOT names a Go 1.27 source tree.
	src := os.Getenv("GOROOT") + "/src/regexp/"
	var lits []string
	for _, name := range []string{"syntax/parse_test.go", "syntax/simplify_test.go", "syntax/prog_test.go", "find_test.go", "all_test.go", "exec_test.go", "onepass_test.go"} {
		lits = append(lits, literals(src+name)...)
	}
	for _, l := range lits {
		emit(l, lits[:0])
	}
	// RE2's search tests: patterns with their strings.
	data, _ := os.ReadFile(src + "testdata/re2-search.txt")
	var strs []string
	mode := ""
	for _, line := range strings.Split(string(data), "\n") {
		switch {
		case line == "strings":
			mode, strs = "s", nil
		case line == "regexps":
			mode = "r"
		case strings.HasPrefix(line, `"`):
			s, err := strconv.Unquote(line)
			if err != nil {
				continue
			}
			if mode == "s" {
				strs = append(strs, s)
			} else {
				emit(s, strs)
			}
		}
	}
	// Random patterns built from fragments.
	r := rand.New(rand.NewSource(27))
	count, _ := strconv.Atoi(os.Args[2])
	for i := 0; i < count; i++ {
		emit(random(r), nil)
	}
	// The limits.
	limits := []string{
		strings.Repeat("(", 999) + "a" + strings.Repeat(")", 999),
		strings.Repeat("(", 1000) + "a" + strings.Repeat(")", 1000),
		strings.Repeat("(", 1001) + "a" + strings.Repeat(")", 1001),
		strings.Repeat("(?:", 1001) + "a" + strings.Repeat(")", 1001),
		strings.Repeat("(?:a", 1001) + strings.Repeat(")", 1001),
		strings.Repeat("(?:a|", 1001) + strings.Repeat(")", 1001),
		strings.Repeat("a*", 1001), strings.Repeat("(a*)", 1001), strings.Repeat("a|", 2000) + "a",
		"(?:a{1000}){1000}", "(a{1000}){2}", "((a{10}){10}){10}", "((a{10}){10}){11}", "(a{2}){2}{2}",
		"\\pL{1000}", "(\\pL{1000}){3}", "(?:\\pL|\\pN){1000}", "[a-z]{1000}", "(?:(?:a{1000})){3}",
		strings.Repeat("a", 3400) + "{1000}", "(" + strings.Repeat("a", 3400) + "){1000}",
		"(?:" + strings.Repeat("ab|", 600) + "c){1000}", strings.Repeat("\\pL", 30000),
		strings.Repeat("[\\pL\\pN]", 30000), strings.Repeat("x{1000}", 3400), strings.Repeat("(?:x{1000})", 3400),
		strings.Repeat("(x{1000})", 3400), "(?:" + strings.Repeat("a{100}", 40) + "){1000}",
		strings.Repeat("(?:a{2}){2}", 10), "(?:(?:(?:(?:(?:(?:(?:(?:(?:(?:a{2}){2}){2}){2}){2}){2}){2}){2}){2}){2})",
		strings.Repeat("(", 500) + strings.Repeat("a|b", 100) + strings.Repeat(")", 500),
		strings.Repeat("(?i)\\pL", 20000), strings.Repeat(".", 4000) + "{1000}",
	}
	for _, l := range limits {
		if len(os.Args) > 3 && len(l) > 30000 {
			continue
		}
		emit(l, nil)
	}
	// Alternations that Go factors and merges.
	alts := []string{"abc|abd|aef|bcx|bcy", "a|b|c", "a|b|[c-d]|e", "(?i)a|A|b", "a|(?i:a)", "a|.", "(?s).|\\n",
		".|\\n", "[^\\n]|\\n", "a+|a*", "[ab]{2}x|[ab]{2}y", "x{2}a|x{2}b|x{3}c", "ab|ac|", "|a|b", "||", "a||b",
		"(?:a|b)|(?:c|d)", "\\d|\\pN", "abc|abc", "(?i)abc|ABD", "k|K|\\x{212a}", "(?i)k|s", "\\b|\\B", "^|$",
		"(?m)^a|^b", "a*?|b+?", "(a)|(a)", "(?P<x>a)|(?P<y>a)", "foo|foobar|foobaz|fo", "\\Aa|\\Ab", "a$|b$|\\z"}
	for _, a := range alts {
		emit(a, nil)
	}
}
