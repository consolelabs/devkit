// devkit-agy-gate answers one agy PreToolUse call for all wired guards at once.
//
//	devkit-agy-gate <hooks-dir> <guard.sh>...   the agy payload on stdin
//	devkit-agy-gate --pins                      the file hashes it was built for
//
// It holds no block rule. For each guard it only decides "this guard surely lets the call through".
// Each doubt (a trigger word, an odd payload, a changed file) runs the real guard through
// anchor-root.sh, so each deny, ask, redaction, module switch and time limit stays in one place.
// The module state needs no check here: a call that the guard lets through also passes with its
// module off. Exit code 10 means "I gave an answer"; run.sh reads any other code as a refusal.
package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode/utf8"
)

// pins is "name=sha256 ..." for the files the fast answers were built against (build.sh sets it).
// Without a matching pin the real guard runs, so a stale binary is slow and never wrong.
var pins string

const (
	answered = 10
	limit    = 28 * time.Second // agy stops the hook after 30 s, and then nobody has refused the call
)

func main() {
	if len(os.Args) == 2 && os.Args[1] == "--pins" {
		fmt.Println(pins)
		return
	}
	if len(os.Args) < 3 {
		os.Exit(2)
	}
	ctx, cancel := context.WithTimeout(context.Background(), limit)
	defer cancel()
	answer := make(chan []byte, 1)
	go func() {
		defer func() {
			if recover() != nil {
				answer <- deny("internal error")
			}
		}()
		raw, err := io.ReadAll(os.Stdin)
		if err != nil {
			answer <- deny("no input")
			return
		}
		answer <- judge(ctx, os.Args[1], os.Args[2:], raw, runGuard)
	}()
	var out []byte
	select {
	case out = <-answer:
	case <-time.After(limit + 500*time.Millisecond): // the guards got their signal at the limit
		out = deny("out of time")
	}
	if _, err := os.Stdout.Write(out); err != nil {
		os.Exit(2)
	}
	os.Exit(answered)
}

func deny(why string) []byte {
	return []byte(`{"decision":"deny","reason":"devkit: agy-gate failed closed (` + why + `)"}` + "\n")
}

// judge returns the answer for agy: empty to allow, else one JSON line. A deny wins over an ask, and
// the first guard in the given order wins among equals. The guards that must run start together, so
// each keeps its own full time limit.
func judge(ctx context.Context, hooks string, guards []string, raw []byte, run func(context.Context, string, string, []byte) ([]byte, error)) []byte {
	c, sure := parse(raw)
	if sure {
		_, err := exec.LookPath("jq") // without jq every guard refuses, so let them say it
		sure = err == nil && pinned(filepath.Join(hooks, "agy-gate", "main.go")) &&
			pinned(filepath.Join(hooks, "anchor-root.sh")) && pinned(filepath.Join(hooks, "entry-normalize.jq"))
	}
	outs := make([][]byte, len(guards))
	var wg sync.WaitGroup
	for i, g := range guards {
		if sure && pinned(g) && c.passes(filepath.Base(g)) {
			continue
		}
		wg.Add(1)
		go func(i int, g string) {
			defer wg.Done()
			out, err := run(ctx, hooks, g, raw)
			if err != nil {
				out = deny(strings.TrimSuffix(filepath.Base(g), ".sh"))
				if filepath.Base(g) == "batch-debt-warn.sh" { // a note, never a gate
					out = nil
				}
			}
			outs[i] = out
		}(i, g)
	}
	wg.Wait()
	var ask []byte
	for _, out := range outs {
		if len(bytes.TrimSpace(out)) == 0 {
			continue
		}
		var v struct {
			Decision string `json:"decision"`
		}
		err := json.Unmarshal(out, &v)
		switch {
		case err == nil && v.Decision == "deny":
			return out
		case err == nil && v.Decision == "ask":
			if ask == nil {
				ask = out
			}
		default:
			return deny("unreadable answer")
		}
	}
	return ask
}

func runGuard(ctx context.Context, hooks, guard string, raw []byte) ([]byte, error) {
	cmd := exec.CommandContext(ctx, "bash", filepath.Join(hooks, "anchor-root.sh"),
		"--runtime", "agy", "--event", "PreToolUse", guard)
	cmd.Stdin = bytes.NewReader(raw)
	cmd.Cancel = func() error { return cmd.Process.Signal(syscall.SIGTERM) } // its trap removes its temp dir
	cmd.WaitDelay = 300 * time.Millisecond
	out, err := cmd.Output()
	if err == nil && len(out) == 0 {
		// A jq that is there but does not work makes a guard end in silence. Without jq it says so itself.
		if jq, e := exec.LookPath("jq"); e == nil {
			err = exec.CommandContext(ctx, jq, "-n", "true").Run()
		}
	}
	return out, err
}

// pinned is true when the file is byte for byte the one this binary was built for.
func pinned(path string) bool {
	b, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	sum := sha256.Sum256(b)
	return strings.Contains(" "+pins+" ", " "+filepath.Base(path)+"="+hex.EncodeToString(sum[:])+" ")
}

// call is the payload as the guards see it, after entry-normalize.jq.
type call struct {
	tool, cmd, file, cwd string
	proof                bool // ship-gate reads .proof_text
}

var tools = map[string]string{
	"run_command": "Bash", "read_file": "Read", "view_file": "Read", "write_file": "Write",
	"edit_file": "Edit", "replace_file_content": "Edit", "multi_replace_file_content": "Edit",
}

// parse reads only the plain shape agy sends. ok is false for anything that jq or bash could read
// in another way: a field of another type, bad UTF-8, a NUL, a tool it does not know.
func parse(raw []byte) (c call, ok bool) {
	var top map[string]any
	if !utf8.Valid(raw) || json.Unmarshal(raw, &top) != nil {
		return c, false
	}
	ok = true
	obj := func(v any) map[string]any {
		m, is := v.(map[string]any)
		ok = ok && (is || v == nil)
		return m
	}
	first := func(vs ...any) string {
		for _, v := range vs {
			if v != nil {
				s, is := v.(string)
				ok = ok && is && !strings.ContainsAny(s, "\x00\uFFFD")
				return s
			}
		}
		return ""
	}
	tc := obj(top["toolCall"])
	args, ti := obj(tc["args"]), obj(top["tool_input"])
	name := first(tc["name"], top["tool_name"])
	c.cmd = first(args["CommandLine"], ti["command"])
	c.file = first(args["Path"], args["AbsolutePath"], args["TargetFile"], ti["file_path"], ti["path"])
	c.cwd = first(top["cwd"])
	if c.cwd == "" {
		if ws, is := top["workspacePaths"].([]any); is && len(ws) > 0 {
			c.cwd = first(ws[0])
		}
	}
	if c.cwd == "" {
		c.cwd, _ = os.Getwd()
	}
	_, c.proof = top["proof_text"]
	c.tool = tools[name]
	return c, ok && c.tool != ""
}

// passes is true only when the guard would let this call through with no output and no log line. Each
// case copies the early exit at the top of that guard, or is stricter. tests/test-agy-gate.sh fails
// when one of those lines changes.
func (c call) passes(guard string) bool {
	switch guard {
	case "safety-gate.sh":
		return !destructive(c.cmd)
	case "ship-gate.sh":
		return !c.proof && !ships(c.cmd)
	case "commit-format.sh", "board-row-gate.sh":
		return !inOrder(c.cmd, "git", "commit")
	case "batch-debt-warn.sh":
		return !inOrder(c.cmd, "gh", "pr", "merge")
	case "money-gate.sh":
		return os.Getenv("MONEY_GATE_REPOS") == ""
	case "secrets-guard.sh":
		switch c.tool {
		case "Bash":
			return c.cmd == "" || c.noSecretWords()
		case "Read", "Edit":
			return c.file == "" || c.notSecret(c.file)
		}
	}
	return false
}

// inOrder is the bash pattern *w1*w2*...*.
func inOrder(s string, words ...string) bool {
	for _, w := range words {
		i := strings.Index(s, w)
		if i < 0 {
			return false
		}
		s = s[i+len(w):]
	}
	return true
}

func hasAny(s string, words ...string) bool {
	for _, w := range words {
		if strings.Contains(s, w) {
			return true
		}
	}
	return false
}

// glue holds the characters that safety-gate.sh drops or turns into a space while it reads a word.
const glue = "'\"\\$()`\n"

// verbs finds a word whose command safety-gate.sh judges, also with glue inside (r\m). A name that
// only holds the letters (format, platform) is no such word.
var verbs = func() *regexp.Regexp {
	var alts []string
	for _, v := range []string{"rm", "find", "kubectl", "psql", "mysql", "sqlite3"} {
		alts = append(alts, strings.Join(strings.Split(v, ""), "["+regexp.QuoteMeta(glue)+"]*"))
	}
	return regexp.MustCompile(`(?:^|[^A-Za-z0-9_.-])(?:` + strings.Join(alts, "|") + `)(?:$|[^A-Za-z0-9_.-])`)
}()

func drop(s, chars string) string {
	return strings.Map(func(r rune) rune {
		if strings.ContainsRune(chars, r) {
			return -1
		}
		return r
	}, s)
}

func destructive(cmd string) bool {
	flat := drop(cmd, glue)
	return inOrder(flat, "git", "push") || inOrder(flat, "git", "reset") || verbs.MatchString(cmd)
}

// ships copies the two case lists at the top of ship-gate.sh.
func ships(cmd string) bool {
	if len(cmd) > 20000 && hasAny(cmd, "erge", "api", "ueuePull") {
		return true
	}
	for _, t := range []string{cmd, drop(cmd, `"'\`)} {
		if inOrder(t, "pr", "merge") || inOrder(t, "merge", "pr") || inOrder(t, "pulls", "merge") || inOrder(t, "merge", "pulls") ||
			hasAny(t, "mergePullRequest", "nablePullRequestAutoMerge", "nqueuePullRequest", "mergeBranch") ||
			inOrder(t, "gh", "api", "refs/heads") || inOrder(t, "gh", "api", "/merges") ||
			inOrder(t, "git", "push") || inOrder(t, "gh", "pr", "create") || inOrder(t, "gh", "pr", "new") {
			return true
		}
		if strings.Contains(t, "api") && hasAny(t, "gh", "$") &&
			hasAny(t, "-X", "--method", "PUT", "POST", "PATCH", "-f", "-F", "--field", "--raw-field", "--input") {
			return true
		}
	}
	return strings.Contains(cmd, "\\\n")
}

// secretText are the names secrets-guard.sh looks for in the text of a command.
var secretText = []string{".ssh", "id_", ".pem", ".key", ".aws/", ".config/gh/", ".config/cloudflared/", ".cloudflared/",
	".gnupg/", ".git-credentials", ".p12", ".kube/config", ".npmrc", ".codex/auth.json"}

var (
	plainHome = regexp.MustCompile(`^/[A-Za-z0-9/._ -]*$`)
	maybeCd   = regexp.MustCompile(`cd(?:[ \t\v\f\r]|[^\x00-\x7F])`)
	cdTarget  = regexp.MustCompile(`cd[ \t\v\f\r]+([^;&| \t\v\f\r]+)`)
	ascii     = regexp.MustCompile(`^[\x00-\x7F]*$`)
)

// noSecretWords is the --check-paths scan of secrets-guard.sh over each word of the command, with each
// possible cd target and not only the one the guard picks.
func (c call) noSecretWords() bool {
	if hasAny(c.cmd, secretText...) || !plainHome.MatchString(os.Getenv("HOME")) {
		return false
	}
	var bases []string
	if maybeCd.MatchString(c.cmd) {
		if !ascii.MatchString(c.cmd) {
			return false
		}
		for _, line := range strings.Split(c.cmd, "\n") {
			for _, m := range cdTarget.FindAllStringSubmatch(line, -1) {
				bases = append(bases, m[1])
			}
		}
	}
	words := strings.FieldsFunc(c.cmd, func(r rune) bool { return strings.ContainsRune(" \t\n\v\f\r", r) })
	if len(words)*len(bases) > 20000 {
		return false // each pair costs a file lookup
	}
	for _, w := range words {
		if !ascii.MatchString(w) && strings.ContainsAny(w, "./") {
			return false // tr and sed split and fold such a word in their own ways
		}
		w = strings.Trim(drop(w, "\"'`"), "()<>{},;")
		if w == "" || w[0] == '-' {
			continue
		}
		if (strings.Contains(w, "/") || w[0] == '.') && !c.notSecret(w) {
			return false
		}
		for _, b := range bases {
			if !c.notSecret(b + "/" + w) {
				return false
			}
		}
	}
	return true
}

// notSecret is true when the path, as written and with its links resolved, is surely no secret file.
// A pattern character is a doubt: the guard expands patterns against the working directory.
func (c call) notSecret(path string) bool {
	home := os.Getenv("HOME")
	if !plainHome.MatchString(home) || !filepath.IsAbs(c.cwd) || filepath.Clean(c.cwd) != c.cwd {
		return false
	}
	if fi, err := os.Stat(c.cwd + "/."); err != nil || !fi.IsDir() {
		return false // the guard then stays in another directory
	}
	if path == "~" || strings.HasPrefix(path, "~/") {
		path = home + path[1:]
	}
	path = strings.NewReplacer("$HOME", home, "${HOME}", home).Replace(path)
	if !strings.HasPrefix(path, "/") {
		path = c.cwd + "/" + path
	}
	for _, b := range []byte(path) {
		if b < ' ' || b > '~' || strings.IndexByte(`*?[\`, b) >= 0 {
			return false
		}
	}
	path = filepath.Clean(path)
	if secretPath(path) {
		return false
	}
	if _, err := os.Stat(path); err != nil {
		return true
	}
	real, err := filepath.EvalSymlinks(path)
	return err == nil && !secretPath(real)
}

// secretPath is wider than SECRET_GLOBS: it ignores case (macOS does), and the home names count
// below any directory. /proc is a doubt, because /proc/self is another process for the guard.
func secretPath(p string) bool {
	p = strings.ToLower(p)
	return strings.HasPrefix(p, "/proc/") || strings.HasSuffix(p, ".pem") || strings.HasSuffix(p, ".p12") || strings.HasSuffix(p, ".pfx") ||
		hasAny(p, "/.env", "/id_", "/.ssh/", "/.aws/", "/.gnupg/", "/.config/gh/", "/.git-credentials", "/.docker/config.json",
			"/.kube/config", "/.npmrc", "/.cloudflared/", "/.config/cloudflared/", "/.codex/", "/library/keychains/")
}
