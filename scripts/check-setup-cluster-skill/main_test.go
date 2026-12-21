package main

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// Each case copies the working tree, breaks one thing the skill names, and
// expects check to report it.
func TestCheck(t *testing.T) {
	cases := []struct {
		name   string
		want   string // substring of a reported problem; "" means no problems
		mutate func(t *testing.T, dir string)
	}{
		{"unchanged", "", func(*testing.T, string) {}},
		{"recipe renamed", "missing just recipe: k3d-up", func(t *testing.T, dir string) {
			// Every justfile in the tree that defines the recipe has to lose it:
			// this repo's examples/minimal keeps its own standalone justfile.
			changed := false
			for _, rel := range []string{"examples/complete/justfile", "examples/minimal/justfile", "examples/onepassword/justfile"} {
				path := filepath.Join(dir, rel)
				data, err := os.ReadFile(path)
				if os.IsNotExist(err) {
					continue
				}
				if err != nil {
					t.Fatal(err)
				}
				if !bytes.Contains(data, []byte("\nk3d-up:")) {
					continue
				}
				if err := os.WriteFile(path, bytes.Replace(data, []byte("\nk3d-up:"), []byte("\nk3d-create:"), 1), 0o644); err != nil {
					t.Fatal(err)
				}
				changed = true
			}
			if !changed {
				t.Fatal("no justfile defines k3d-up; update this case")
			}
		}},
		{"template key missing", "lacks verdaccio.htpasswd", replace(skillDir+"/secrets.template.yaml", `  htpasswd: "ci:!login-disabled"`+"\n", "")},
		{"error text changed", `"coder_external_auth_enabled requires" is not in`, replace("terraform/coder.tf", "coder_external_auth_enabled requires", "coder external auth needs")},
		{"repo username input renamed", `"argocd_repo_username" is not in terraform/variables.tf`, replaceAll("terraform/variables.tf", "argocd_repo_username", "argocd_repo_user")},
		{"output renamed", "output argocd_url is missing in examples/complete", replace("examples/complete/outputs.tf", `output "argocd_url"`, `output "argocd_address"`)},
		{"TF_VAR renamed", "sops-age.md: TF_VAR_coder_on is not a variable of examples/complete", replace(skillDir+"/sops-age.md", "mise exec -- just provision", "TF_VAR_coder_on=false mise exec -- just provision")},
		{"workspace config moved", "missing path: .devcontainer/devcontainer.json", rename(".devcontainer/devcontainer.json", ".devcontainer/dc.json")},
		{"link broken", "SKILL.md: broken link sops.md", replace(skillDir+"/SKILL.md", "[sops-age.md](sops-age.md)", "[sops-age.md](sops.md)")},
		{"new skill file is checked", "names a missing path: scripts/nope.sh", write(skillDir+"/extra.md", "Run `scripts/nope.sh`.\n")},
		{"anchor renamed", "broken anchor prerequisites.md#check-the-oauth-pair", replace(skillDir+"/prerequisites.md", "### Check the OAuth pair", "### Check the pair")},
		{"anchor in another folder renamed", "broken anchor", replace(".devcontainer/README.md", "### Colima on macOS", "### Colima")},
		{"step 6 adds the ignored secrets without -f", "SKILL.md: .gitignore hides *.enc.yaml but no step adds them", replace(skillDir+"/SKILL.md", "xargs -0 git add -f --", "xargs -0 git add --")},
		{"the update block adds the ignored secrets without -f", "repo.md: .gitignore hides *.enc.yaml but no step adds them", replace(skillDir+"/repo.md", "xargs -0 git add -f --", "xargs -0 git add --")},
		{"unclosed code fence", "unclosed code fence in extra.md", write(skillDir+"/extra.md", "Run it:\n```bash\njust k3d-up\n")},
		{"bare anchor to a missing heading", "extra.md: broken anchor #no-such-heading", write(skillDir+"/extra.md", "See [x](#no-such-heading).\n")},
		{"bare anchor to a heading of the same file", "", write(skillDir+"/extra.md", "# Top\n\nBack to [top](#top).\n")},
		{"a shell comment saying just is not a recipe", "", write(skillDir+"/extra.md", "```bash\n# run it just once\njust k3d-up\njust provision # then just wait\n```\n")},
		{"a recipe next to a shell comment is still checked", "names a missing just recipe: no-such-recipe", write(skillDir+"/extra.md", "```bash\n# run it just once\njust no-such-recipe\n```\n")},
		{"prose saying just is not a recipe", "", write(skillDir+"/extra.md", "Install just the core apps first, then just wait.\n")},
		{"fenced just recipe is checked", "names a missing just recipe: no-such-recipe", write(skillDir+"/extra.md", "```bash\njust no-such-recipe\n```\n")},
		{"inline just recipe is checked", "names a missing just recipe: no-such-recipe", write(skillDir+"/extra.md", "Run `just no-such-recipe` next.\n")},
		{"path needs a left boundary", "", write(skillDir+"/extra.md", "Not a repo path: `subscripts/nope.sh`.\n")},
		{"TF_VAR in SKILL.md checked", "SKILL.md: TF_VAR_coder_on is not a variable of examples/complete", replace(skillDir+"/SKILL.md", "turn Coder off (apps.md)", "`TF_VAR_coder_on=false`")},
		{"app argument renamed in the module", "apps.md: forgejo_enabled is not a variable of terraform/", replace("terraform/variables.tf", `variable "forgejo_enabled"`, `variable "forgejo_on"`)},
		{"app argument not set by the example", "apps.md: vaultwarden_enabled is not set in examples/complete/main.tf", replace("examples/complete/main.tf", "  vaultwarden_enabled = true", "  # vaultwarden off")},
		{"Argo CD row renamed", "apps.md: Argo CD row app-onetimesecret is not in argocd/config/features.yaml", replace("argocd/config/features.yaml", "- name: app-onetimesecret\n", "- name: app-ots\n")},
		{"devbox mentioned", "still mentions devbox", replace(skillDir+"/prerequisites.md", "mise exec --", "devbox run --")},
		{"consumer artifacts may be absent", "", func(t *testing.T, dir string) {
			// A repo with no .sops.yaml commits no *.enc.yaml either: both are
			// rendered by `just secrets-init` with the user's own key.
			for _, rel := range []string{"argocd/apps/homepage/sopssecret-homepage-auth.enc.yaml", "examples/complete/secrets.enc.yaml"} {
				if err := os.Remove(filepath.Join(dir, rel)); err != nil && !os.IsNotExist(err) {
					t.Fatal(err)
				}
			}
			if err := os.Remove(filepath.Join(dir, ".sops.yaml")); err != nil && !os.IsNotExist(err) {
				t.Fatal(err)
			}
		}},
		{"a repo that commits encrypted files must have them", "missing path: examples/complete/secrets.enc.yaml", func(t *testing.T, dir string) {
			if err := os.Remove(filepath.Join(dir, "examples/complete/secrets.enc.yaml")); err != nil && !os.IsNotExist(err) {
				t.Fatal(err)
			}
			write(".sops.yaml", "creation_rules:\n  - age: age1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq\n")(t, dir)
		}},
		{"skill too long", "more than 160", func(t *testing.T, dir string) {
			f, err := os.OpenFile(filepath.Join(dir, skillDir, "SKILL.md"), os.O_APPEND|os.O_WRONLY, 0)
			if err != nil {
				t.Fatal(err)
			}
			defer f.Close()
			if _, err := f.WriteString(strings.Repeat("filler\n", 200)); err != nil {
				t.Fatal(err)
			}
		}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			t.Parallel()
			dir := copyTree(t)
			c.mutate(t, dir)
			problems := check(dir)
			if c.want == "" {
				if len(problems) > 0 {
					t.Fatalf("want no problems, got %q", problems)
				}
				return
			}
			for _, p := range problems {
				if strings.Contains(p, c.want) {
					return
				}
			}
			t.Fatalf("want a problem containing %q, got %q", c.want, problems)
		})
	}
}

// copyTree copies the repo's tracked and untracked-but-not-ignored files.
func copyTree(t *testing.T) string {
	t.Helper()
	root, err := filepath.Abs("../..")
	if err != nil {
		t.Fatal(err)
	}
	out, err := exec.Command("git", "-C", root, "ls-files", "-co", "--exclude-standard", "-z").Output()
	if err != nil {
		t.Fatalf("git ls-files: %v", err)
	}
	dir := t.TempDir()
	for _, rel := range bytes.Split(bytes.TrimRight(out, "\x00"), []byte{0}) {
		data, err := os.ReadFile(filepath.Join(root, string(rel)))
		if err != nil {
			continue // deleted in the working tree, or a directory entry (submodule)
		}
		dst := filepath.Join(dir, string(rel))
		if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(dst, data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return dir
}

// replace fails the test when old is absent, so a case cannot pass by editing nothing.
func replace(rel, old, new string) func(*testing.T, string) {
	return func(t *testing.T, dir string) {
		path := filepath.Join(dir, rel)
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Contains(data, []byte(old)) {
			t.Fatalf("%s does not contain %q", rel, old)
		}
		if err := os.WriteFile(path, bytes.Replace(data, []byte(old), []byte(new), 1), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

// replaceAll is replace for every occurrence, for a name that appears in
// several places of one file.
func replaceAll(rel, old, new string) func(*testing.T, string) {
	return func(t *testing.T, dir string) {
		path := filepath.Join(dir, rel)
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Contains(data, []byte(old)) {
			t.Fatalf("%s does not contain %q", rel, old)
		}
		if err := os.WriteFile(path, bytes.ReplaceAll(data, []byte(old), []byte(new)), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

func write(rel, text string) func(*testing.T, string) {
	return func(t *testing.T, dir string) {
		if err := os.WriteFile(filepath.Join(dir, rel), []byte(text), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

func rename(from, to string) func(*testing.T, string) {
	return func(t *testing.T, dir string) {
		if err := os.Rename(filepath.Join(dir, from), filepath.Join(dir, to)); err != nil {
			t.Fatal(err)
		}
	}
}

func TestHeadingSlugs(t *testing.T) {
	// Known limit: a literal "Foo-1" heading after two "Foo" headings collides
	// with the generated "foo-1"; GitHub renames the literal one, this does not.
	cases := []struct {
		name string
		md   string
		want []string
	}{
		{"plain", "### Colima on macOS\n## Check the OAuth pair\n", []string{"colima-on-macos", "check-the-oauth-pair"}},
		{"punctuation is dropped, each space becomes a dash", "## A & B\n", []string{"a--b"}},
		{"repeats are numbered", "# Foo\n## Foo\n### Foo\n", []string{"foo", "foo-1", "foo-2"}},
		{"a comment inside a fenced block is no heading", "# A\n```bash\n# comment\n```\n## B\n", []string{"a", "b"}},
		{"a link in a heading counts as its text", "## See [docs](x.md) now\n", []string{"see-docs-now"}},
		{"a hash without a space is no heading", "#nospace\n    # indented\n", nil},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if got := headingSlugs(c.md); !slices.Equal(got, c.want) {
				t.Fatalf("headingSlugs(%q) = %q, want %q", c.md, got, c.want)
			}
		})
	}
}
