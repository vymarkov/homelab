// Command check-setup-cluster-skill fails when the setup-cluster skill names a
// just recipe, example variable or output, secrets key, repo path or error
// text that the repo no longer has. A rename there must fail here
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
	{"argocd_repo_username", "terraform/variables.tf"},
	{"argocd_github_repo_url", "terraform/variables.tf"},
	{"AGE_RECIPIENT", "scripts/secrets-init.sh"},
}

var (
	urlRe             = regexp.MustCompile("[a-z]+://[^ )>`\"]*") // https://…/docs/… is not a repo path
	linkRe            = regexp.MustCompile(`\]\(([^)]+)\)`)
	pathRe            = regexp.MustCompile(`(?:^|[^A-Za-z0-9_./-])((?:\.agents|\.devcontainer|argocd|docs|examples|scripts|terraform)/[A-Za-z0-9._/<>*-]*[A-Za-z0-9_>*])`)
	fenceRe           = regexp.MustCompile("(?s)```.*?```")
	headingPunctRe    = regexp.MustCompile(`[^\p{L}\p{N} _-]`)
	headingLinkRe     = regexp.MustCompile(`\[([^\]]*)\]\([^)]*\)`)
	inlineRe          = regexp.MustCompile("`[^`\\n]+`")
	shellCommentRe    = regexp.MustCompile(`(?m)(^|\s)#.*$`)
	justRe            = regexp.MustCompile(`\bjust (?:--justfile [^ ]+ )?([a-z][a-z0-9-]*)`)
	gitignoreHidesEnc = regexp.MustCompile(`(?m)^\*\.enc\.yaml$`)
	tfVarRe           = regexp.MustCompile(`TF_VAR_([a-z0-9_]+)`)
	outputRe          = regexp.MustCompile(`output -raw ([a-z0-9_]+)`)
	secretsRe         = regexp.MustCompile(`local\.secrets((?:\.[a-z0-9_]+)+)`)
)

// exampleDir is the Terraform root the skill drives.
const exampleDir = "examples/complete"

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
		// An unclosed fence would pair with the next file's first fence in the
		// text below and swap what counts as code and what counts as prose.
		fences := 0
		for _, line := range strings.Split(docs[name], "\n") {
			if strings.HasPrefix(strings.TrimSpace(line), "```") {
				fences++
			}
		}
		if fences%2 != 0 {
			r.fail("unclosed code fence in %s", name)
		}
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

	// 2. Relative links resolve, and a #anchor names a heading of its target
	// (a bare #anchor is checked against the same file).
	for _, name := range slices.Sorted(maps.Keys(docs)) {
		for _, link := range submatches(linkRe, docs[name]) {
			target, anchor, _ := strings.Cut(link, "#")
			if strings.HasPrefix(link, "http:") || strings.HasPrefix(link, "https:") || strings.HasPrefix(link, "mailto:") {
				continue
			}
			rel := filepath.Join(skillDir, target)
			if target == "" {
				rel = filepath.Join(skillDir, name)
			}
			if !r.exists(rel) {
				r.fail("%s: broken link %s", name, link)
			} else if anchor != "" && strings.HasSuffix(rel, ".md") && !slices.Contains(headingSlugs(r.read(rel)), anchor) {
				r.fail("%s: broken anchor %s", name, link)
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
	for _, recipe := range uniq(submatches(justRe, codeOf(prose))) {
		re := regexp.MustCompile(`(?m)^` + regexp.QuoteMeta(recipe) + `( [^:\n]*)?:([^=]|$)`)
		if !re.MatchString(justfiles) {
			r.fail("names a missing just recipe: %s", recipe)
		}
	}

	// 5. TF_VAR_ names are variables of the root; outputs exist there.
	for _, name := range slices.Sorted(maps.Keys(docs)) {
		for _, v := range uniq(submatches(tfVarRe, docs[name])) {
			if !strings.Contains(r.read(exampleDir+"/variables.tf"), fmt.Sprintf("variable %q", v)) {
				r.fail("%s: TF_VAR_%s is not a variable of %s", name, v, exampleDir)
			}
		}
	}
	for _, out := range uniq(submatches(outputRe, prose)) {
		if !strings.Contains(r.readAll(exampleDir+"/*.tf"), fmt.Sprintf("output %q", out)) {
			r.fail("output %s is missing in %s", out, exampleDir)
		}
	}
	if !strings.Contains(r.read("terraform/variables.tf"), `variable "argocd_github_repo_url"`) {
		r.fail("terraform/ has no argocd_github_repo_url input")
	}

	// 6. The secrets skeleton has every key examples/complete/main.tf reads without try().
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

	// 7. Error text and env vars the skill points the agent at are still emitted or read.
	for _, w := range watchedText {
		if !strings.Contains(all.String(), w.text) {
			r.fail("the skill no longer mentions %q: drop it from watchedText", w.text)
		}
		if !strings.Contains(r.read(w.file), w.text) {
			r.fail("%q is not in %s", w.text, w.file)
		}
	}
	// 8. The toolchain is mise. A leftover devbox line sends the agent to a tool
	// the repo no longer has, which is exactly the drift that happened.
	if strings.Contains(strings.ToLower(all.String()), "devbox") {
		r.fail("the skill still mentions devbox; the repo installs tools with mise")
	}

	// 9. Each app row in apps.md names Terraform arguments that the module
	// declares and examples/complete/main.tf sets, and Argo CD rows that
	// features.yaml has: the skill flips exactly these together.
	checkApps(&r, docs["apps.md"])
	// 10. .gitignore hides *.enc.yaml on purpose, so a plain `git add argocd`
	// leaves the encrypted secrets out of the commit and the push carries none.
	// The steps that commit them must add them with -f.
	if gitignoreHidesEnc.MatchString(r.read(".gitignore")) {
		for _, name := range []string{"SKILL.md", "repo.md"} {
			if !strings.Contains(docs[name], "git add -f") {
				r.fail("%s: .gitignore hides *.enc.yaml but no step adds them with `git add -f`", name)
			}
		}
	}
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

// headingSlugs returns the GitHub anchors of the headings of a markdown file:
// lowercase, punctuation dropped, spaces to "-", repeats numbered -1, -2.
func headingSlugs(md string) []string {
	var slugs []string
	seen := map[string]int{}
	for _, line := range strings.Split(fenceRe.ReplaceAllString(md, ""), "\n") {
		text, ok := strings.CutPrefix(strings.TrimLeft(line, "#"), " ")
		if !ok || !strings.HasPrefix(line, "#") {
			continue
		}
		slug := strings.ReplaceAll(strings.ToLower(headingPunctRe.ReplaceAllString(headingLinkRe.ReplaceAllString(strings.TrimSpace(text), "$1"), "")), " ", "-")
		if n := seen[slug]; n > 0 {
			slugs = append(slugs, fmt.Sprintf("%s-%d", slug, n))
		} else {
			slugs = append(slugs, slug)
		}
		seen[slug]++
	}
	return slugs
}

// codeOf returns only the fenced blocks and inline `code` of s, so the word
// "just" in ordinary prose is not read as a just command. Shell comments are
// dropped from the fenced blocks for the same reason ("# run it just once").
func codeOf(s string) string {
	fenced := fenceRe.FindAllString(s, -1)
	for i, block := range fenced {
		fenced[i] = shellCommentRe.ReplaceAllString(block, "")
	}
	rest := fenceRe.ReplaceAllString(s, "")
	return strings.Join(append(fenced, inlineRe.FindAllString(rest, -1)...), "\n")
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
