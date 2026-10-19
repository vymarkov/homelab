// Renders an ApplicationSet templatePatch with Go text/template + sprig
// (missingkey=error), matching the ApplicationSet controller — not Helm.
package main

import (
	"fmt"
	"os"
	"strings"
	"text/template"

	"github.com/Masterminds/sprig/v3"
	"sigs.k8s.io/yaml"
)

func main() {
	if len(os.Args) != 3 {
		fmt.Fprintf(os.Stderr, "usage: homepage-appset-render PATCH.yaml ITEM.yaml\n")
		os.Exit(2)
	}
	patch, err := os.ReadFile(os.Args[1])
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	item, err := os.ReadFile(os.Args[2])
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	var data map[string]interface{}
	if err := yaml.Unmarshal(item, &data); err != nil {
		fmt.Fprintf(os.Stderr, "item yaml: %v\n", err)
		os.Exit(1)
	}
	tpl, err := template.New("templatePatch").
		Option("missingkey=error").
		Funcs(sprig.TxtFuncMap()).
		Parse(string(patch))
	if err != nil {
		fmt.Fprintf(os.Stderr, "parse: %v\n", err)
		os.Exit(1)
	}
	var out strings.Builder
	if err := tpl.Execute(&out, data); err != nil {
		fmt.Fprintf(os.Stderr, "execute: %v\n", err)
		os.Exit(1)
	}
	if _, err := os.Stdout.WriteString(out.String()); err != nil {
		os.Exit(1)
	}
}
