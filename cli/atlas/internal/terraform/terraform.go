package terraform

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os/exec"
	"sort"
	"strings"
)

// Engine is the narrow terraform surface the orchestrator depends on.
type Engine interface {
	Init(ctx context.Context) error
	StateList(ctx context.Context) ([]string, error) // never passes -var
	Apply(ctx context.Context, vars map[string]string) error
	Output(ctx context.Context, name string) (string, error) // never passes -var
}

type engine struct {
	bin string
	dir string
	env []string
}

// New creates an Engine that runs bin in dir with exactly env as its
// environment (build it with ChildEnv).
//
// Plain exec, not tfexec: tfexec.SetEnv rejects TF_VAR_* (ErrManualEnvVar),
// but ADR-046 requires secret values to reach terraform only via TF_VAR_* in the
// child env, never via -var argv. cmd.Env = env keeps that (and the scrub)
// exact for every command.
func New(bin, dir string, env []string) (Engine, error) {
	return &engine{bin: bin, dir: dir, env: env}, nil
}

func (e *engine) run(ctx context.Context, args ...string) (stdout, stderr string, err error) {
	cmd := exec.CommandContext(ctx, e.bin, args...)
	cmd.Dir = e.dir
	cmd.Env = e.env
	var out, errBuf bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errBuf
	err = cmd.Run()
	return out.String(), errBuf.String(), err
}

// Init runs terraform init without upgrading providers.
func (e *engine) Init(ctx context.Context) error {
	_, stderr, err := e.run(ctx, "init", "-no-color", "-input=false")
	if err != nil {
		return fmt.Errorf("init failed: %w\nstderr: %s", err, strings.TrimSpace(stderr))
	}
	return nil
}

// StateList runs `terraform state list` (all modules, e.g. module.k8s.helm_release.argocd[0]).
// A missing state is an empty list. It never passes -var.
func (e *engine) StateList(ctx context.Context) ([]string, error) {
	stdout, stderr, err := e.run(ctx, "state", "list", "-no-color")
	if err != nil {
		if strings.Contains(stderr, "No state file was found") {
			return nil, nil
		}
		return nil, fmt.Errorf("terraform state list: %w: %s", err, strings.TrimSpace(stderr))
	}
	var addrs []string
	for _, line := range strings.Split(stdout, "\n") {
		if line = strings.TrimSpace(line); line != "" {
			addrs = append(addrs, line)
		}
	}
	return addrs, nil
}

// Apply runs terraform apply with -var k=v for each entry (sorted by key),
// -auto-approve, and -input=false. Secret values are not in vars; they
// arrive via TF_VAR_* in the child env (see New).
func (e *engine) Apply(ctx context.Context, vars map[string]string) error {
	args := []string{"apply", "-no-color", "-auto-approve", "-input=false"}
	if vars != nil {
		var keys []string
		for k := range vars {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		for _, k := range keys {
			args = append(args, "-var", k+"="+vars[k])
		}
	}
	_, stderr, err := e.run(ctx, args...)
	if err != nil {
		return fmt.Errorf("apply failed: %w\nstderr: %s", err, strings.TrimSpace(stderr))
	}
	return nil
}

// Output returns the value of a single output. For string outputs the value
// is returned unquoted; for other JSON values the raw JSON is returned.
// It never passes -var flags.
func (e *engine) Output(ctx context.Context, name string) (string, error) {
	stdout, stderr, err := e.run(ctx, "output", "-no-color", "-json")
	if err != nil {
		return "", fmt.Errorf("Output: %w: %s", err, strings.TrimSpace(stderr))
	}
	var out map[string]struct {
		Value json.RawMessage `json:"value"`
	}
	if err := json.Unmarshal([]byte(stdout), &out); err != nil {
		return "", fmt.Errorf("Output: %w", err)
	}
	meta, ok := out[name]
	if !ok {
		return "", fmt.Errorf("output %q not found", name)
	}
	if meta.Value == nil {
		return "", nil
	}

	// Try to unmarshal as a string first
	var s string
	if err := json.Unmarshal(meta.Value, &s); err == nil {
		return s, nil
	}

	// Return raw JSON for non-string values
	return string(meta.Value), nil
}
