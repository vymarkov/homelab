package cmd

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"os/user"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/spf13/cobra"
	"github.com/vymarkov/homelab/cli/atlas/internal/bootstrap"
	"github.com/vymarkov/homelab/cli/atlas/internal/cluster/k3d"
	"github.com/vymarkov/homelab/cli/atlas/internal/config"
	"github.com/vymarkov/homelab/cli/atlas/internal/kube"
	"github.com/vymarkov/homelab/cli/atlas/internal/lock"
	"github.com/vymarkov/homelab/cli/atlas/internal/modschema"
	"github.com/vymarkov/homelab/cli/atlas/internal/render"
	"github.com/vymarkov/homelab/cli/atlas/internal/secrets"
	"github.com/vymarkov/homelab/cli/atlas/internal/target"
	"github.com/vymarkov/homelab/cli/atlas/internal/terraform"
	"github.com/vymarkov/homelab/cli/atlas/internal/tools"
)

// upInput carries the inputs for runUp, making it testable without cobra.
type upInput struct {
	Cwd         string
	ConfigPath  string
	Env         string // --env flag only; ResolveEnv applies ATLAS_ENV and config
	Cluster     string
	ToolsDir    string
	Local       bool
	DryRun      bool
	WaitTimeout time.Duration
	Environ     []string
	Stderr      io.Writer
	Stdout      io.Writer
}

// upDeps holds the collaborators of runUp, allowing injection for tests.
type upDeps struct {
	EnsureTool func(ctx context.Context, cacheDir, tool string) (string, error)
	NewEngine  func(bin, dir string, env []string) (terraform.Engine, error)
	NewK3d     func(bin string) k3d.Cluster
	Docker     dockerAPI
	NewKube    func(kubeconfig string) (kube.Kube, error)
	Probe      func(ctx context.Context, url string) (bool, error)
	Run        func(ctx context.Context, d bootstrap.Deps, o bootstrap.Options) error
}

func realUpDeps() upDeps {
	return upDeps{
		EnsureTool: tools.Ensure,
		NewEngine:  terraform.New,
		NewK3d:     k3d.New,
		Docker:     realDocker{},
		NewKube:    kube.New,
		Probe:      HTTPProbe,
		Run:        bootstrap.Run,
	}
}

// runUp executes the local up flow. It returns an *ExitError for usage errors
// (code 2) and system errors (code 1).
func runUp(ctx context.Context, in upInput, d upDeps) error {
	// (a) Find repository root.
	root, err := RepoRoot(in.Cwd)
	if err != nil {
		return Usage("not inside the repository (no .git or atlas.yaml found above %s): %s", in.Cwd, err)
	}

	// (b) Resolve config path.
	cfgPath := in.ConfigPath
	if !filepath.IsAbs(cfgPath) {
		// Try relative to Cwd first.
		absFromCwd := filepath.Join(in.Cwd, cfgPath)
		if _, statErr := os.Stat(absFromCwd); statErr == nil {
			cfgPath = absFromCwd
		} else {
			// Try relative to root.
			cfgPath = filepath.Join(root, cfgPath)
		}
	}
	cfg, err := config.Load(cfgPath)
	if err != nil {
		return Usage("load config %s: %s", cfgPath, err)
	}
	if err := cfg.Validate(); err != nil {
		return Usage("validate config %s: %s", cfgPath, err)
	}

	resolvedEnv, err := config.ResolveEnv(in.Local, in.Env, cfg, in.Environ)
	if err != nil {
		return Usage("%s", err)
	}

	// (c) Resolve secrets file.
	secretsFile := cfg.Secrets.File
	if !filepath.IsAbs(secretsFile) {
		secretsFile = filepath.Join(root, secretsFile)
	}
	if _, err := os.Stat(secretsFile); os.IsNotExist(err) {
		// Collect sorted dotted keys from secrets.map.
		var keys []string
		for _, entry := range cfg.Secrets.Map {
			keys = append(keys, entry.Key)
		}
		sort.Strings(keys)
		return Usage("secrets file %s not found. Create it: `age-keygen -o ~/.config/sops/age/keys.txt`, add the public key to .sops.yaml, then `sops --encrypt` a YAML with these keys: %s", secretsFile, strings.Join(keys, ", "))
	}
	store, err := secrets.OpenSOPS(secretsFile)
	if err != nil {
		// Plain error (exit 1) for secrets decryption errors.
		return fmt.Errorf("open secrets %s: %w", secretsFile, err)
	}
	res, err := secrets.Resolve(store, cfg.Secrets.Map)
	if err != nil {
		return Usage("resolve secrets: %s", err)
	}

	// (d) Module schema + validation render.
	vars, err := modschema.FromDir(filepath.Join(root, "terraform"))
	if err != nil {
		return Usage("load module schema: %s", err)
	}
	if _, err := render.Render(cfg, res, vars, resolvedEnv); err != nil {
		return Usage("render validation: %s", err)
	}

	// (e) Resolve target name and local target.
	name := in.Cluster
	if name == "" {
		name = cfg.Target.K3dName
	}
	if name == "" {
		name = "atlas"
	}
	t, err := target.ResolveLocal(root, name)
	if err != nil {
		return Usage("resolve target: %s", err)
	}

	stateHasData := StateHasData(t.Dir)
	if in.DryRun {
		printDryRun(in.Stdout, t, name, resolvedEnv, stateHasData)
		return nil
	}

	// (f) Acquire lock.
	lockPath := filepath.Join(t.Dir, ".apply.lock")
	release, err := lock.Acquire(lockPath)
	if err != nil {
		// lock.ErrHeld is returned as-is (exit 1) with the lock message.
		return err
	}
	defer release()

	// (g) Ensure tools.
	tfBin, err := d.EnsureTool(ctx, in.ToolsDir, "terraform")
	if err != nil {
		return fmt.Errorf("ensure terraform: %w", err)
	}
	k3dBin, err := d.EnsureTool(ctx, in.ToolsDir, "k3d")
	if err != nil {
		return fmt.Errorf("ensure k3d: %w", err)
	}
	fmt.Fprintf(in.Stderr, "using terraform %s\n", tfBin)
	fmt.Fprintf(in.Stderr, "using k3d %s\n", k3dBin)

	// (h) Build tfvars and engine environment.
	tfvars := make(map[string]string)
	for _, s := range res {
		if !s.Null {
			tfvars[s.Name] = s.Value
		}
	}
	env := terraform.ChildEnv(in.Environ, t.Kubeconfig, tfvars)
	engine, err := d.NewEngine(tfBin, t.Dir, env)
	if err != nil {
		return fmt.Errorf("create engine: %w", err)
	}

	// (i) Build bootstrap deps and run.
	k := d.NewK3d(k3dBin)
	if config.ExplicitEnv(in.Env, cfg, in.Environ) == "" {
		if err := guardSharedEnv(ctx, k, name, resolvedEnv); err != nil {
			return err
		}
	}
	localCluster := &localCluster{K3d: k, Docker: d.Docker, Name: name}
	budgets := bootstrap.BudgetsForTimeout(in.WaitTimeout)
	slog.Debug("bootstrap budgets", "timeout", in.WaitTimeout)

	opts := bootstrap.Options{
		Local:        true,
		Env:          resolvedEnv,
		StateHasData: stateHasData,
	}

	bootstrapDeps := bootstrap.Deps{
		Cluster: localCluster,
		Prepare: prepare(t, k, "k3d-"+name, func() ([]byte, error) {
			return render.Render(cfg, res, vars, resolvedEnv)
		}),
		Engine: engine,
		NewKube: func() (kube.Kube, error) {
			return d.NewKube(t.Kubeconfig)
		},
		HTTPOK:  d.Probe,
		Budgets: budgets,
		Logf: func(format string, args ...any) {
			fmt.Fprintf(in.Stderr, format+"\n", args...)
		},
	}

	err = d.Run(ctx, bootstrapDeps, opts)
	if err != nil {
		// bootstrap.ErrOrphanedState => ExitError code 1.
		if errors.Is(err, bootstrap.ErrOrphanedState) {
			return &ExitError{Code: 1, Err: err}
		}
		return err
	}

	// Success: print output summary.
	outputNames := []string{"argocd_url", "pocket_id_app_url", "homepage_url"}
	for _, name := range outputNames {
		v, err := engine.Output(ctx, name)
		if err != nil {
			fmt.Fprintf(in.Stdout, "%s: n/a\n", name)
		} else {
			fmt.Fprintf(in.Stdout, "%s: %s\n", name, v)
		}
	}
	fmt.Fprintf(in.Stdout, "admin password: run `terraform output -raw argocd_admin_password` in %s\n", t.Dir)

	return nil
}

// guardSharedEnv refuses to run next to another k3d cluster when env was
// derived, not chosen. `just k3d-up` derives the same env on this host, so two
// clusters would claim the same Tailscale MagicDNS names; the second gets a "-1"
// suffix and the Pocket ID URL check never matches (ADR-046 §3).
func guardSharedEnv(ctx context.Context, k k3d.Cluster, name, env string) error {
	names, err := k.List(ctx)
	if err != nil {
		return fmt.Errorf("list k3d clusters: %w", err)
	}
	for _, n := range names {
		if n != name {
			return fmt.Errorf("k3d cluster %q already exists and env %q was derived from this host, so both clusters would claim the same MagicDNS names; delete it, or choose a distinct env with --env or ATLAS_ENV", n, env)
		}
	}
	return nil
}

func printDryRun(w io.Writer, t target.Target, cluster, env string, stateHasData bool) {
	fmt.Fprintf(w, "dry-run: target %s\n", t.ID)
	fmt.Fprintf(w, "dry-run: cluster %s env %s state=%s\n", cluster, env, dryRunStateLabel(stateHasData))
	fmt.Fprintf(w, "dry-run: would ensure k3d cluster (if missing), render %s/main.tf.json, terraform init, staged applies, waits, full apply\n", t.Dir)
	fmt.Fprintf(w, "dry-run: adopting resources from another state is not supported in v1\n")
}

func dryRunStateLabel(stateHasData bool) string {
	if stateHasData {
		return "existing"
	}
	return "empty"
}

// newUpCmd creates the "atlas up" command.
func newUpCmd() *cobra.Command {
	var local bool
	var clusterName string
	var toolsDir string

	cmd := &cobra.Command{
		Use:   "up",
		Short: "Provision a local k3d cluster and apply infrastructure",
		Long: `Provision a local k3d cluster and apply the Terraform module.

Without --local, atlas up requires an existing cluster target (--kubeconfig or
--context flags), which are not yet implemented in this build.

Atlas provisions from empty state only. Importing or adopting resources created
by another bootstrap tool (for example just provision) is not supported in v1.`,
		RunE: func(cmd *cobra.Command, args []string) error {
			cwd, err := os.Getwd()
			if err != nil {
				return Usage("get current directory: %s", err)
			}

			// Resolve --tools-cache: env ATLAS_TOOLS_DIR, then os user cache dir.
			toolsDir = inToolsDir
			if toolsDir == "" {
				toolsDir = os.Getenv("ATLAS_TOOLS_DIR")
			}
			if toolsDir == "" {
				usr, err := user.Current()
				if err != nil {
					return Usage("get current user: %s", err)
				}
				toolsDir = filepath.Join(usr.HomeDir, ".cache", "atlas", "bin")
			}

			in := upInput{
				Cwd:         cwd,
				ConfigPath:  configPath,
				Env:         envName,
				Cluster:     clusterName,
				ToolsDir:    toolsDir,
				Local:       local,
				DryRun:      dryRun,
				WaitTimeout: waitTimeout,
				Environ:     os.Environ(),
				Stderr:      cmd.ErrOrStderr(),
				Stdout:      cmd.OutOrStdout(),
			}

			if !local {
				return Usage("atlas up needs a target: pass --local (existing-cluster targets are not in this build)")
			}

			return runUp(cmd.Context(), in, realUpDeps())
		},
	}

	cmd.Flags().BoolVar(&local, "local", false, "provision a local k3d cluster")
	cmd.Flags().StringVar(&clusterName, "cluster", "", "k3d cluster name with --local (default: target.k3d_name, then \"atlas\")")
	cmd.Flags().StringVar(&inToolsDir, "tools-cache", "", "tool cache directory (default: $ATLAS_TOOLS_DIR, then ~/.cache/atlas/bin)")

	return cmd
}
