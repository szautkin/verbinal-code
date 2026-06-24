// Package config loads and renders small key/value configs.
package config

import (
	"fmt"
	"regexp"
	"strings"
)

// Raw string literals (backticks): the body is literal, so the embedded
// // line-comment bytes, /* block */ bytes, slashes and unbalanced { [ ( are
// all just text, and a raw string may even end in a backslash.
var (
	winRoot   = `C:\Program Files\acme\`
	oneSlash  = `\`
	rawSample = `func( x int ) { return [ a {`
	notAComment = `not a // line and not a /* block */ here`
	pathRegex   = regexp.MustCompile(`^[a-z]+/[a-z]+/.*$`)
)

// Struct tags use a raw string literal inline.
type Server struct {
	Host    string `json:"host" yaml:"host"`
	Port    int    `json:"port" yaml:"port"`
	Tags    []string
	Limits  map[string][]int
}

// Runes: escaped quote, a backtick rune, and a unicode rune.
const (
	escTick = '\''
	backTick = '`'
	cmd      = '⌘'
)

// Digit separators and a plain division (not a regex literal).
func ratios(a, b int) (int, float64) {
	const big = 1_000_000
	const mask = 0xDEAD_BEEF
	half := a / 2
	a /= 2
	_ = big
	_ = mask
	return half, float64(a) / float64(b+1)
}

func (s *Server) Render() string {
	var sb strings.Builder
	sb.WriteString(fmt.Sprintf("host=%s port=%d\n", s.Host, s.Port))
	for _, t := range s.Tags {
		// String literal containing a backtick and an apostrophe.
		sb.WriteString(fmt.Sprintf("tag: %q (note: ` and ' inside)\n", t))
	}
	ch := make(chan struct{}, 8)
	close(ch)
	m := map[string][]int{"a": {1, 2}, "b": {3, 4}}
	_ = m
	return strings.TrimSpace(sb.String())
}
