// Package modschema parses Terraform variable declarations and validates
// inputs against the resulting schema.
package modschema

import (
	"encoding/json"
	"fmt"
	"path/filepath"
	"sort"
	"strings"

	"github.com/hashicorp/hcl/v2/hclparse"
	"github.com/hashicorp/hcl/v2/hclsyntax"
)

// Var represents a Terraform variable declaration.
// Required is true when the variable has no `default` attribute.
type Var struct {
	Name      string
	Required  bool
	Sensitive bool
}

// FromDir parses every *.tf file in dir (non-recursive) and returns
// all variable declarations sorted by Name.
func FromDir(dir string) ([]Var, error) {
	files, err := filepath.Glob(filepath.Join(dir, "*.tf"))
	if err != nil {
		return nil, fmt.Errorf("glob tf files: %w", err)
	}
	if len(files) == 0 {
		return nil, fmt.Errorf("no .tf files found in %s", dir)
	}
	var allVars []Var
	parser := hclparse.NewParser()
	for _, f := range files {
		file, diags := parser.ParseHCLFile(f)
		if diags.HasErrors() {
			return nil, fmt.Errorf("parse %s: %s", filepath.Base(f), diags.Error())
		}
		body, ok := file.Body.(*hclsyntax.Body)
		if !ok {
			continue
		}
		for _, block := range body.Blocks {
			if block.Type != "variable" {
				continue
			}
			if len(block.Labels) < 1 {
				continue
			}
			name := block.Labels[0]

			required := true
			if _, hasDefault := block.Body.Attributes["default"]; hasDefault {
				required = false
			}

			sensitive := false
			if sensAttr, hasSens := block.Body.Attributes["sensitive"]; hasSens {
				sensVal, diags := sensAttr.Expr.Value(nil)
				if !diags.HasErrors() && sensVal.IsKnown() && sensVal.True() {
					sensitive = true
				}
			}

			allVars = append(allVars, Var{
				Name:      name,
				Required:  required,
				Sensitive: sensitive,
			})
		}
	}
	sort.Slice(allVars, func(i, j int) bool {
		return allVars[i].Name < allVars[j].Name
	})
	return allVars, nil
}

// CheckInputs validates that module keys and secret names are known variables,
// that no name appears in both module and secrets, and that all required
// variables are satisfied by module, secrets, or rendered inputs.
func CheckInputs(vars []Var, module map[string]any, secrets []string, rendered []string) error {
	// Build set of known variable names.
	varNames := make(map[string]bool, len(vars))
	for _, v := range vars {
		varNames[v.Name] = true
	}

	// Check module keys.
	for key := range module {
		if !varNames[key] {
			return fmt.Errorf("unknown module key: %s", key)
		}
	}

	// Check secret names.
	for _, s := range secrets {
		if !varNames[s] {
			return fmt.Errorf("unknown secret name: %s", s)
		}
	}

	// Check for names in both module and secrets.
	for name := range module {
		for _, s := range secrets {
			if name == s {
				return fmt.Errorf("variable %s appears in both module and secrets", name)
			}
		}
	}

	// Build set of provided names (module keys + secret names + rendered).
	provided := make(map[string]bool)
	for k := range module {
		provided[k] = true
	}
	for _, s := range secrets {
		provided[s] = true
	}
	for _, r := range rendered {
		provided[r] = true
	}

	// Check all required vars are provided.
	var missing []string
	for _, v := range vars {
		if v.Required && !provided[v.Name] {
			missing = append(missing, v.Name)
		}
	}
	if len(missing) > 0 {
		sort.Strings(missing)
		return fmt.Errorf("missing required variables: %s", strings.Join(missing, ", "))
	}

	return nil
}

// Marshal serializes vars to a JSON byte slice (indented with 2 spaces, stable order).
func Marshal(vars []Var) ([]byte, error) {
	type varEntry struct {
		Name      string `json:"name"`
		Required  bool   `json:"required"`
		Sensitive bool   `json:"sensitive"`
	}
	entries := make([]varEntry, len(vars))
	for i, v := range vars {
		entries[i] = varEntry{
			Name:      v.Name,
			Required:  v.Required,
			Sensitive: v.Sensitive,
		}
	}
	return json.MarshalIndent(entries, "", "  ")
}
