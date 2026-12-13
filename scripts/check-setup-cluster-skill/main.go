// Command check-setup-cluster-skill fails when the setup-cluster skill names a
// just recipe, example variable or output, 1Password label, secrets key, repo
// path or error text that the repo no longer has. A rename there must fail here
// instead of silently sending a first-time user's agent the wrong way.
//
// Usage: go run . [ROOT]   (default: the repo that contains the working directory)
package main

import (
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"sigs.k8s.io/yaml"
)

const skillDir = ".agents/skills/setup-cluster"

// Each piece of error text or env var the skill tells the agent to look for,
// and the files that must still emit or read it.
var watchedText = []struct{ text, file string }{
	{"coder_external_auth_enabled requires", "terraform/coder.tf"},
	{"backstage_enabled requires argocd_github_token", "terraform/backstage.tf"},
	{"Pocket ID MagicDNS not reachable", "examples/justfile.common"},
	{"argocd app wait platform-pocket-id", "examples/justfile.common"},
	{"/healthz", "examples/justfile.common"},
	{"argocd_code_revision", "terraform/variables.tf"},
	{"OP_SERVICE_ACCOUNT_TOKEN", "examples/justfile.common"},
	{"AGE_RECIPIENT", "scripts/secrets-init.sh"},
}

var (
	urlRe      = regexp.MustCompile("[a-z]+://[^ )>`\"]*") // https://…/docs/… and op://…/terraform/… are not repo paths
	linkRe     = regexp.MustCompile(`\]\(([^)]+)\)`)
	pathRe     = regexp.MustCompile(`(?:^|[^A-Za-z0-9_./-])((?:\.agents|\.devcontainer|argocd|docs|examples|scripts|terraform)/[A-Za-z0-9._/<>*-]*[A-Za-z0-9_>*])`)
	justRe     = regexp.MustCompile(`\bjust (?:--justfile [^ ]+ )?([a-z][a-z0-9-]*)`)
	tfVarRe    = regexp.MustCompile(`TF_VAR_([a-z0-9_]+)`)
	outputRe   = regexp.MustCompile(`output -raw ([a-z0-9_]+)`)
	opFieldRe  = regexp.MustCompile(`op_fields\["([a-z0-9_]+)"\]`)
	opTryRe    = regexp.MustCompile(`try\(local\.op_fields\["([a-z0-9_]+)"\]`)
	opLabelRe  = regexp.MustCompile(`"label": "([a-z0-9_]+)"`)
	secretsRe  = regexp.MustCompile(`local\.secrets((?:\.[a-z0-9_]+)+)`)
	exampleDir = map[string]string{"sops-age.md": "examples/complete", "onepassword.md": "examples/onepassword"}
)

func main() {
	root := ""
	if len(os.Args) > 1 {
		root = os.Args[1]
	} else {
		var err error
		if root, err = findRoot(); err != nil {
			fmt.Fprintln(os.Stderr, "check-setup-cluster-skill:", err)
			os.Exit(2)
		}
	}
	problems := check(root)
	for _, p := range problems {
		fmt.Fprintln(os.Stderr, "check-setup-cluster-skill:", p)
	}
	if len(problems) > 0 {
		os.Exit(1)
	}
}

func findRoot() (string, error) {
	dir, err := os.Getwd()
	if err != nil {
		return "", err
	}
	for {
		if _, err := os.Stat(filepath.Join(dir, skillDir)); err == nil {
			return dir, nil
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return "", fmt.Errorf("no %s above the working directory; pass ROOT", skillDir)
		}
		dir = parent
	}
}

// check returns one line per problem; none means the skill matches the repo.
func check(root string) []string {
	r := repo{root: root}
	docs := map[string]string{}
	files, _ := filepath.Glob(filepath.Join(root, skillDir, "*.md"))
	if len(files) == 0 {
		r.fail("no *.md files in %s", skillDir)
	}
	for _, f := range files {
		name := filepath.Base(f)
		docs[name] = r.read(filepath.Join(skillDir, name))
	}
	var all strings.Builder
	for _, name := range slices.Sorted(maps.Keys(docs)) {
		all.WriteString(docs[name])
	}
	prose := urlRe.ReplaceAllString(all.String(), "")

	// 1. Discoverable, and short enough to stay read.
	skill := strings.Split(docs["SKILL.md"], "\n")
	if len(skill) < 2 || skill[1] != "name: setup-cluster" {
		r.fail("SKILL.md frontmatter name is not setup-cluster")
	}
	if n := strings.Count(docs["SKILL.md"], "\n"); n > 160 {
		r.fail("SKILL.md is %d lines, more than 160", n)
	}

	// 2. Relative links resolve (a bare #anchor is skipped).
	for _, name := range slices.Sorted(maps.Keys(docs)) {
		for _, link := range submatches(linkRe, docs[name]) {
			target, _, _ := strings.Cut(link, "#")
			if target == "" || strings.HasPrefix(link, "http:") || strings.HasPrefix(link, "https:") || strings.HasPrefix(link, "mailto:") {
				continue
			}
			if !r.exists(filepath.Join(skillDir, target)) {
				r.fail("%s: broken link %s", name, link)
			}
		}
	}

	// 3. Named repo paths exist. Placeholders (<root>), globs and Terraform state are not files yet.
	// A repo that commits no .sops.yaml also commits no *.enc.yaml: `just
	// secrets-init` renders those from the *.yaml.example templates with the
	// user's own key, so the skill naming one is correct even while it is absent.
	encryptedCommitted := r.exists(".sops.yaml")
	for _, p := range uniq(submatches(pathRe, prose)) {
		if strings.ContainsAny(p, "<*") || strings.HasSuffix(p, ".tfstate") {
			continue
		}
		if !r.exists(p) {
			if !encryptedCommitted && strings.HasSuffix(p, ".enc.yaml") {
				continue
			}
			r.fail("names a missing path: %s", p)
		}
	}
	if encryptedCommitted {
		var sops struct {
			CreationRules []sopsRule `json:"creation_rules"`
		}
		if err := yaml.Unmarshal([]byte(r.read(".sops.yaml")), &sops); err != nil || len(sops.CreationRules) == 0 ||
			slices.ContainsFunc(sops.CreationRules, func(c sopsRule) bool { return c.Age == "" }) {
			r.fail(".sops.yaml has no creation_rules[].age to rewrite")
		}
	}

	// 4. Named just recipes exist (a recipe line, not a `name :=` assignment).
	justfiles := r.readAll("justfile", "examples/*/justfile", "examples/justfile.common", "backstage/justfile")
	for _, recipe := range uniq(submatches(justRe, prose)) {
		re := regexp.MustCompile(`(?m)^` + regexp.QuoteMeta(recipe) + `( [^:\n]*)?:([^=]|$)`)
		if !re.MatchString(justfiles) {
			r.fail("names a missing just recipe: %s", recipe)
		}
	}

	// 5. A path file's TF_VAR_ names are variables of its own root, any other
	// file's of either root; outputs exist in both roots (<root>).
	roots := slices.Sorted(maps.Values(exampleDir))
	for _, name := range slices.Sorted(maps.Keys(docs)) {
		dirs := roots
		if dir, ok := exampleDir[name]; ok {
			dirs = []string{dir}
		}
		for _, v := range uniq(submatches(tfVarRe, docs[name])) {
			if !slices.ContainsFunc(dirs, func(dir string) bool {
				return strings.Contains(r.read(filepath.Join(dir, "variables.tf")), fmt.Sprintf("variable %q", v))
			}) {
				r.fail("%s: TF_VAR_%s is not a variable of %s", name, v, strings.Join(dirs, " or "))
			}
		}
	}
	for _, out := range uniq(submatches(outputRe, prose)) {
		for _, dir := range roots {
			if !strings.Contains(r.readAll(dir+"/*.tf"), fmt.Sprintf("output %q", out)) {
				r.fail("output %s is missing in %s", out, dir)
			}
		}
	}
	if !strings.Contains(r.read("terraform/variables.tf"), `variable "argocd_github_repo_url"`) {
		r.fail("terraform/ has no argocd_github_repo_url input")
	}

	// 6. The 1Password item has exactly the labels examples/onepassword/main.tf
	// requires; a label it reads through try() is optional but still named.
	opMain := r.read("examples/onepassword/main.tf")
	optional := uniq(submatches(opTryRe, opMain))
	want := slices.DeleteFunc(uniq(submatches(opFieldRe, opMain)), func(l string) bool { return slices.Contains(optional, l) })
	have := slices.DeleteFunc(uniq(submatches(opLabelRe, docs["onepassword.md"])), func(l string) bool {
		return l == "terraform" || l == "password" // the section and the service-account item
	})
	for _, l := range want {
		if !slices.Contains(have, l) {
			r.fail("onepassword.md item lacks label %s (examples/onepassword/main.tf reads it)", l)
		}
	}
	for _, l := range have {
		if !slices.Contains(want, l) && !slices.Contains(optional, l) {
			r.fail("onepassword.md item has label %s that examples/onepassword/main.tf never reads", l)
		}
	}
	for _, l := range optional {
		if !strings.Contains(docs["onepassword.md"], l) {
			r.fail("onepassword.md never names optional label %s (examples/onepassword/main.tf reads it)", l)
		}
	}

	// 7. The secrets skeleton has every key examples/complete/main.tf reads without try().
	var tmpl map[string]any
	if err := yaml.Unmarshal([]byte(r.read(filepath.Join(skillDir, "secrets.template.yaml"))), &tmpl); err != nil {
		r.fail("secrets.template.yaml: %v", err)
	}
	var strict []string
	for _, line := range strings.Split(r.read("examples/complete/main.tf"), "\n") {
		if !strings.Contains(line, "try(") {
			strict = append(strict, submatches(secretsRe, line)...)
		}
	}
	for _, key := range uniq(strict) {
		key = strings.TrimPrefix(key, ".")
		if !hasKey(tmpl, strings.Split(key, ".")) {
			r.fail("secrets.template.yaml lacks %s (examples/complete/main.tf reads it without try())", key)
		}
	}

	// 8. Error text and env vars the skill points the agent at are still emitted or read.
	for _, w := range watchedText {
		if !strings.Contains(all.String(), w.text) {
			r.fail("the skill no longer mentions %q: drop it from watchedText", w.text)
		}
		if !strings.Contains(r.read(w.file), w.text) {
			r.fail("%q is not in %s", w.text, w.file)
		}
	}
	// 9. The toolchain is mise. A leftover devbox line sends the agent to a tool
	// the repo no longer has, which is exactly the drift that happened.
	if strings.Contains(strings.ToLower(all.String()), "devbox") {
		r.fail("the skill still mentions devbox; the repo installs tools with mise")
	}

	// 10. Each app row in apps.md names Terraform arguments that the module
	// declares and examples/complete/main.tf sets, and Argo CD rows that
	// features.yaml has: the skill flips exactly these together.
	checkApps(&r, docs["apps.md"])
	return r.problems
}

var (
	tfArgRe   = regexp.MustCompile("`([a-z0-9_]+_enabled)`")
	argoRowRe = regexp.MustCompile("`((?:app|platform)-[a-z0-9-]+)`")
)

func checkApps(r *repo, apps string) {
	module := r.readAll("terraform/*.tf")
	example := r.read("examples/complete/main.tf")
	var features []struct {
		Name string `json:"name"`
	}
	if err := yaml.Unmarshal([]byte(r.read("argocd/config/features.yaml")), &features); err != nil {
		r.fail("argocd/config/features.yaml: %v", err)
	}
	names := make([]string, 0, len(features))
	for _, f := range features {
		names = append(names, f.Name)
	}
	rows := 0
	for _, line := range strings.Split(apps, "\n") {
		cells := strings.Split(line, "|")
		if len(cells) != 7 || strings.Contains(cells[1], "---") || strings.TrimSpace(cells[1]) == "App" {
			continue
		}
		rows++
		for _, arg := range submatches(tfArgRe, cells[3]) {
			if !strings.Contains(module, fmt.Sprintf("variable %q", arg)) {
				r.fail("apps.md: %s is not a variable of terraform/", arg)
			}
			if !regexp.MustCompile(`(?m)^\s+` + arg + `\s*=`).MatchString(example) {
				r.fail("apps.md: %s is not set in examples/complete/main.tf", arg)
			}
		}
		for _, row := range submatches(argoRowRe, cells[4]) {
			if !slices.Contains(names, row) {
				r.fail("apps.md: Argo CD row %s is not in argocd/config/features.yaml", row)
			}
		}
	}
	if rows == 0 {
		r.fail("apps.md has no app rows")
	}
}

type sopsRule struct {
	Age string `json:"age"`
}

type repo struct {
	root     string
	problems []string
}

func (r *repo) fail(format string, args ...any) {
	r.problems = append(r.problems, fmt.Sprintf(format, args...))
}

func (r *repo) exists(rel string) bool {
	_, err := os.Stat(filepath.Join(r.root, rel))
	return err == nil
}

// read returns the file, or "" after recording the problem, so one missing
// file is reported once instead of aborting every other check.
func (r *repo) read(rel string) string {
	b, err := os.ReadFile(filepath.Join(r.root, rel))
	if err != nil {
		r.fail("cannot read %s: %v", rel, err)
		return ""
	}
	return string(b)
}

// readAll concatenates the contents of every file that matches the patterns.
func (r *repo) readAll(patterns ...string) string {
	var b strings.Builder
	for _, p := range patterns {
		matches, _ := filepath.Glob(filepath.Join(r.root, p))
		for _, m := range matches {
			if data, err := os.ReadFile(m); err == nil {
				b.Write(data)
				b.WriteByte('\n')
			}
		}
	}
	return b.String()
}

func hasKey(m map[string]any, path []string) bool {
	v, ok := m[path[0]]
	if !ok || len(path) == 1 {
		return ok
	}
	next, isMap := v.(map[string]any)
	return isMap && hasKey(next, path[1:])
}

func submatches(re *regexp.Regexp, s string) []string {
	var out []string
	for _, m := range re.FindAllStringSubmatch(s, -1) {
		out = append(out, m[1])
	}
	return out
}

func uniq(s []string) []string { return slices.Compact(slices.Sorted(slices.Values(s))) }
