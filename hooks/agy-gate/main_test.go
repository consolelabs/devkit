package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"math/rand"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"
)

var shellGuards = []string{"safety-gate", "ship-gate", "commit-format", "board-row-gate", "batch-debt-warn", "secrets-guard"}

// world is a home and a repo with secrets in them, and the real hooks pinned as build.sh does it.
func world(t testing.TB) (hooks, home, repo string) {
	t.Helper()
	hooks, _ = filepath.Abs("..")
	pins = ""
	for _, f := range append([]string{"agy-gate/main.go", "anchor-root.sh", "entry-normalize.jq", "money-gate.sh"}, scripts(shellGuards)...) {
		pin(t, filepath.Join(hooks, f))
	}
	dir, _ := filepath.EvalSymlinks(t.TempDir())
	home, repo = dir+"/home", dir+"/repo"
	for _, f := range []string{home + "/.ssh/config", home + "/.aws/credentials", home + "/.npmrc", repo + "/.env",
		repo + "/server.pem", repo + "/src/a.go", repo + "/sub/b.go", repo + "/README.md"} {
		must(t, os.MkdirAll(filepath.Dir(f), 0o755))
		must(t, os.WriteFile(f, []byte("x"), 0o600))
	}
	must(t, os.Symlink(repo+"/.env", repo+"/src/link"))
	must(t, os.Symlink(home+"/.aws", repo+"/sub/conf"))
	t.Setenv("HOME", home)
	t.Setenv("MONEY_GATE_REPOS", "")
	return hooks, home, repo
}

func must(t testing.TB, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func pin(t testing.TB, path string) {
	b, err := os.ReadFile(path)
	must(t, err)
	sum := sha256.Sum256(b)
	pins += " " + filepath.Base(path) + "=" + hex.EncodeToString(sum[:])
}

func scripts(names []string) (out []string) {
	for _, n := range names {
		out = append(out, n+".sh")
	}
	return out
}

// ran gives the guards that a payload starts, in place of running them.
func ran(hooks string, guards []string, payload string) string {
	var mu sync.Mutex
	var got []string
	var paths []string
	for _, g := range guards {
		paths = append(paths, filepath.Join(hooks, g+".sh"))
	}
	judge(context.Background(), hooks, paths, []byte(payload), func(_ context.Context, _, g string, _ []byte) ([]byte, error) {
		mu.Lock()
		defer mu.Unlock()
		got = append(got, strings.TrimSuffix(filepath.Base(g), ".sh"))
		return nil, nil
	})
	sort.Strings(got)
	return strings.Join(got, " ")
}

func payload(tool, cwd, key, val string) string {
	b, _ := json.Marshal(map[string]any{"cwd": cwd, "toolCall": map[string]any{"name": tool, "args": map[string]any{key: val}}})
	return string(b)
}

func TestRoutineCommandsStartNothing(t *testing.T) {
	hooks, _, repo := world(t)
	for _, c := range []string{"ls -la", "git status", "git diff HEAD~1 -- src/a.go", "cat README.md", "rg -n 'func main' src", "pytest -q",
		"npx vitest run", "go test ./... 2>/dev/null", "cd src && ls", "cd sub; cat b.go", "echo format platform permission finding", "",
		"echo đã xong", "sed -n 1,5p ./README.md", "ls /", "git log --oneline | head -5", "npm run confirm-form",
		"echo " + strings.Repeat("plain words ", 200000)} {
		if got := ran(hooks, shellGuards, payload("run_command", repo, "CommandLine", c)); got != "" {
			t.Errorf("%.60q started %s", c, got)
		}
	}
}

func TestDoubtStartsTheGuard(t *testing.T) {
	hooks, home, repo := world(t)
	for c, guard := range map[string]string{
		"rm -rf /": "safety-gate", `r\m -rf /`: "safety-gate", "r\"\"m -rf /": "safety-gate", "r\\\nm -rf /": "safety-gate", "echo $(rm -rf /)": "safety-gate",
		"/bin/rm -rf /": "safety-gate", "find . -delete": "safety-gate", "git push -f": "safety-gate", "git reset --hard": "safety-gate",
		"kubectl delete pod x": "safety-gate", "psql <<E\nDROP TABLE x\nE": "safety-gate", "true;rm -rf /": "safety-gate", strings.Repeat("a ", 400000) + "; rm -rf /": "safety-gate",
		"git push origin main": "ship-gate", "git pu\\\nsh": "ship-gate", "gh pr merge 1": "ship-gate", "gh pr mer''ge 1": "ship-gate", "gh pr create": "ship-gate",
		"gh pr new": "ship-gate", "gh api -X PUT x": "ship-gate", "gh api x -f a=b": "ship-gate", "$G api --input x": "ship-gate", "echo " + strings.Repeat("x", 20001) + " api": "ship-gate",
		"git commit -m bad": "commit-format", "git -C x commit": "board-row-gate", "ls; gh pr merge 2": "batch-debt-warn",
		"cat .env": "secrets-guard", "cat src/link": "secrets-guard", "cd src && cat link": "secrets-guard", "cd sub\ncat conf/credentials": "secrets-guard",
		"cat ./.ENV": "secrets-guard", "cat ~/.npmrc": "secrets-guard", "cat ${HOME}/.aws/credentials": "secrets-guard", "cat src/../.env": "secrets-guard",
		"cat ./.e*": "secrets-guard", "cat server.pem": "secrets-guard", "cat \".env\"": "secrets-guard", "ssh -i k x": "", "cat ~/.ssh/config": "secrets-guard",
		"(cat < .env)": "secrets-guard", "cat ./é": "secrets-guard", "cd\u2003src && cat link": "secrets-guard", "cat " + home + "/.npmrc": "secrets-guard", "cat /proc/self/cwd/x": "secrets-guard",
	} {
		got := " " + ran(hooks, shellGuards, payload("run_command", repo, "CommandLine", c)) + " "
		if !strings.Contains(got, " "+guard+" ") && (guard != "" || got != "  ") {
			t.Errorf("%.60q started%s, want %s", c, got, guard)
		}
	}
	if got := ran(hooks, shellGuards, `{"cwd":"/","proof_text":"","toolCall":{"name":"run_command","args":{"CommandLine":"ls"}}}`); got != "ship-gate" {
		t.Errorf("proof_text started %q", got)
	}
}

// Every glob of SECRET_GLOBS, read from the guard itself, must be a doubt for a read and for a command.
func TestSecretGlobs(t *testing.T) {
	hooks, home, repo := world(t)
	src, err := os.ReadFile(hooks + "/secrets-guard.sh")
	must(t, err)
	block := regexp.MustCompile(`(?s)\nSECRET_GLOBS=\(\n(.*?)\n\)`).FindSubmatch(src)
	if block == nil {
		t.Fatal("no SECRET_GLOBS in secrets-guard.sh")
	}
	globs := strings.Fields(drop(string(block[1]), `"'`))
	if len(globs) < 25 {
		t.Fatalf("only %d globs read", len(globs))
	}
	for _, g := range globs {
		p := strings.NewReplacer("$HOME", home, "*", "x").Replace(g)
		if !strings.HasPrefix(p, "/") {
			p = "/" + p
		}
		for _, in := range []string{payload("view_file", repo, "AbsolutePath", p), payload("edit_file", repo, "TargetFile", p), payload("run_command", repo, "CommandLine", "nl "+p)} {
			if ran(hooks, []string{"secrets-guard"}, in) == "" {
				t.Errorf("%s: %s passed without the guard", g, in)
			}
		}
	}
}

func TestFileTools(t *testing.T) {
	hooks, _, repo := world(t)
	both := []string{"secrets-guard", "money-gate"}
	for p, want := range map[string]string{repo + "/src/a.go": "", "src/a.go": "", "/no/such": "", "": "", repo + "/a b.txt": "",
		repo + "/src/link": "secrets-guard", ".env": "secrets-guard", repo + "/.env\n": "secrets-guard", "app/[id]/x": "secrets-guard", "sub/conf/credentials": "secrets-guard"} {
		for _, tool := range []string{"edit_file", "replace_file_content", "multi_replace_file_content", "read_file"} {
			if got := ran(hooks, both, payload(tool, repo, "TargetFile", p)); got != want {
				t.Errorf("%s %q started %q, want %q", tool, p, got, want)
			}
		}
	}
	t.Setenv("MONEY_GATE_REPOS", "bank")
	if got := ran(hooks, []string{"money-gate"}, payload("write_file", repo, "Path", "x")); got != "money-gate" {
		t.Errorf("armed money-gate did not start")
	}
	t.Setenv("HOME", "")
	if got := ran(hooks, []string{"secrets-guard"}, payload("run_command", repo, "CommandLine", "ls")); got != "secrets-guard" {
		t.Errorf("no HOME: ls started %q", got)
	}
	if got := ran(hooks, both, payload("read_file", repo, "Path", "x")); !strings.Contains(got, "secrets-guard") {
		t.Errorf("no HOME: started %q", got)
	}
}

func TestOddPayloadStartsEveryGuard(t *testing.T) {
	hooks, _, _ := world(t)
	all := append([]string{}, shellGuards...)
	sort.Strings(all)
	for _, in := range []string{"", "not json", "null", "[1]", "{}", `{"toolCall":{"name":"run_command","args":{"CommandLine":"ls"}}} {}`,
		`{"toolCall":"x","tool_name":"run_command"}`, `{"toolCall":{"name":"run_command","args":{"CommandLine":["ls"]}}}`,
		`{"toolCall":{"name":"run_command","args":{"CommandLine":"r\u0000m -rf /"}}}`, `{"toolCall":{"name":"run_command","args":{"CommandLine":"\ud800"}}}`,
		`{"toolCall":{"name":"new_tool","args":{"CommandLine":"ls"}}}`, "{\"toolCall\":{\"name\":\"run_command\",\"args\":{\"CommandLine\":\"\xff\"}}}",
		`{"cwd":7,"toolCall":{"name":"run_command","args":{"CommandLine":"ls"}}}`, `{"ToolCall":{"name":"run_command","args":{"CommandLine":"ls"}}}`} {
		if got := ran(hooks, shellGuards, in); got != strings.Join(all, " ") {
			t.Errorf("%q started %q", in, got)
		}
	}
	dup := `{"cwd":"/","toolCall":{"name":"run_command","args":{"CommandLine":"ls","CommandLine":"rm -rf /"}}}`
	if got := ran(hooks, shellGuards, dup); got != "safety-gate" {
		t.Errorf("a repeated key started %q; jq reads the last one", got)
	}
}

func TestChangedFileStartsTheGuard(t *testing.T) {
	hooks, _, repo := world(t)
	ls := payload("run_command", repo, "CommandLine", "ls")
	good := pins
	for file, want := range map[string]string{"safety-gate.sh": "safety-gate", "anchor-root.sh": "safety-gate ship-gate", "entry-normalize.jq": "safety-gate ship-gate", "main.go": "safety-gate ship-gate"} {
		pins = strings.Replace(good, file+"=", file+"=0", 1)
		if got := ran(hooks, []string{"safety-gate", "ship-gate"}, ls); got != want {
			t.Errorf("changed %s: started %q, want %q", file, got, want)
		}
	}
	pins = good
	if got := ran(hooks, []string{"no-such-guard"}, ls); got != "no-such-guard" {
		t.Errorf("a missing guard started %q", got)
	}
	t.Setenv("PATH", t.TempDir())
	if got := ran(hooks, []string{"safety-gate"}, ls); got != "safety-gate" {
		t.Errorf("no jq: started %q", got)
	}
}

// The guards start together, a deny wins over an earlier ask, and no answer is a refusal.
func TestAnswers(t *testing.T) {
	const d1, d2, ask = `{"decision":"deny","reason":"one"}`, `{"decision":"deny","reason":"two"}`, `{"decision":"ask","reason":"sure?"}`
	for _, c := range []struct {
		name, want string
		outs       map[string]string
	}{
		{"all allow", "", map[string]string{"a.sh": "", "b.sh": "\n"}},
		{"first deny wins", d1, map[string]string{"a.sh": d1, "b.sh": d2}},
		{"deny over ask", d2, map[string]string{"a.sh": ask, "b.sh": d2}},
		{"ask", ask, map[string]string{"a.sh": "", "b.sh": ask}},
		{"guard failed", string(deny("b")), map[string]string{"a.sh": ask, "b.sh": "ERR"}},
		{"unreadable", string(deny("unreadable answer")), map[string]string{"a.sh": "hello", "b.sh": ""}},
		{"unknown decision", string(deny("unreadable answer")), map[string]string{"a.sh": `{"decision":"allow"}`, "b.sh": ""}},
		{"note failed", "", map[string]string{"a.sh": "", "batch-debt-warn.sh": "ERR"}},
	} {
		var all sync.WaitGroup
		all.Add(len(c.outs))
		var guards []string
		for g := range c.outs {
			guards = append(guards, g)
		}
		sort.Strings(guards)
		got := judge(context.Background(), "/none", guards, []byte("{}"), func(_ context.Context, _, g string, _ []byte) ([]byte, error) {
			all.Done()
			all.Wait() // returns only when every guard has started
			if c.outs[g] == "ERR" {
				return nil, errors.New("crash")
			}
			return []byte(c.outs[g]), nil
		})
		if string(got) != c.want {
			t.Errorf("%s: got %s want %s", c.name, got, c.want)
		}
	}
}

func TestTimeLimitRefuses(t *testing.T) {
	dir := t.TempDir()
	must(t, os.WriteFile(dir+"/anchor-root.sh", []byte("exec sleep 600\n"), 0o600))
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel()
	if got := judge(ctx, dir, []string{"safety-gate.sh"}, []byte("{}"), runGuard); string(got) != string(deny("safety-gate")) {
		t.Errorf("a guard that never ends gave %q", got)
	}
}

// Blocked commands with random damage: whatever the gate passes alone, the real guard must pass too.
func TestRandomCommandsAgainstTheGuards(t *testing.T) {
	hooks, _, repo := world(t)
	seeds := map[string][]string{
		"safety-gate.sh":   {"rm -rf /", "find . -delete", "git push origin main", "git reset --hard", "kubectl delete pod x", "bash -c 'rm -rf /'", "echo $(rm -rf /)", "psql -c 'DROP TABLE x'"},
		"secrets-guard.sh": {"cat .env", "cd src && cat link", "cat src/link", "cd sub\ncat conf/credentials", "cat ~/.ssh/config", "cat $HOME/.npmrc", "cat server.pem"},
		"commit-format.sh": {"git commit -m 'bad subject'", "git commit -am bad"},
	}
	glue := []string{"'", `"`, `\`, "$", "(", ")", "`", "\n", "\\\n", "$((", "))", "<<E\n", "#", ";", "&", "|", "{", ">", "<", "_", "/", "-", ".", " ", "\t", "\r", "é", "\u00a0", "*"}
	r := rand.New(rand.NewSource(1))
	passed := 0
	for guard, cmds := range seeds {
		for i := 0; i < 120; i++ {
			c := cmds[i%len(cmds)]
			for n := 1 + r.Intn(3); n > 0; n-- {
				at := r.Intn(len(c) + 1)
				c = c[:at] + glue[r.Intn(len(glue))] + c[at+min(r.Intn(2), len(c)-at):]
			}
			in, ok := parse([]byte(payload("run_command", repo, "CommandLine", c)))
			if !ok || !in.passes(guard) {
				continue
			}
			passed++
			b, _ := json.Marshal(map[string]any{"cwd": repo, "tool_name": "Bash", "tool_input": map[string]any{"command": in.cmd}})
			cmd := exec.Command("bash", filepath.Join(hooks, guard), "--check-paths")
			cmd.Dir, cmd.Stdin = repo, strings.NewReader(string(b))
			cmd.Env = append(os.Environ(), "KIT_LEDGER_DIR="+t.TempDir())
			if out, err := cmd.Output(); err != nil || len(out) > 0 {
				t.Errorf("%s stops %q, the gate lets it through", guard, c)
			}
		}
	}
	if passed < 20 {
		t.Errorf("only %d commands reached a guard", passed)
	}
}
