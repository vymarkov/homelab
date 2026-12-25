// Package bootstrap implements the staged bootstrap order of ADR-046 §8 as pure
// logic over small interfaces: cluster, terraform engine and Kubernetes readiness checks.
package bootstrap

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/vymarkov/homelab/cli/atlas/internal/kube"
	"github.com/vymarkov/homelab/cli/atlas/internal/terraform"
)

// ErrOrphanedState is returned when a local cluster is missing but the
// target already has state: its gates would skip stages for a cluster that is gone.
var ErrOrphanedState = errors.New("local cluster is missing but this target already has state; move the target directory .atlas/clusters/local-<name>/ aside (`atlas down --local` arrives in Phase 2) and then run `atlas up --local` again")

const (
	addrArgoHelm = "module.k8s.helm_release.argocd[0]"
	addrArgoRoot = "module.k8s.kubernetes_manifest.argocd_root[0]"

	pocketIDApp = "platform-pocket-id"
)

// LocalCluster is the local k3d cluster lifecycle.
type LocalCluster interface {
	Exists(ctx context.Context) (bool, error)
	Create(ctx context.Context) error
}

// Budgets are the polling budgets of the wait stages.
type Budgets struct {
	ArgoTries, AppExistTries, AppHealthTries, DNSTries int
	ArgoEvery, AppExistEvery, AppHealthEvery, DNSEvery time.Duration
}

// DefaultBudgets: Argo CD 60x10s, Application exists 60x10s, healthy 900s,
// MagicDNS 15x5s (each probe may hold up to 90s for the first cert, so ~24 min worst case).
func DefaultBudgets() Budgets {
	return Budgets{
		ArgoTries: 60, ArgoEvery: 10 * time.Second,
		AppExistTries: 60, AppExistEvery: 10 * time.Second,
		AppHealthTries: 90, AppHealthEvery: 10 * time.Second,
		DNSTries: 15, DNSEvery: 5 * time.Second,
	}
}

// BudgetsForTimeout applies the same total wait budget to each bootstrap wait
// (ADR-046 §8). Zero duration keeps DefaultBudgets.
func BudgetsForTimeout(total time.Duration) Budgets {
	if total <= 0 {
		return DefaultBudgets()
	}
	every10 := 10 * time.Second
	every5 := 5 * time.Second
	tries10 := int(total / every10)
	if tries10 < 1 {
		tries10 = 1
	}
	tries5 := int(total / every5)
	if tries5 < 1 {
		tries5 = 1
	}
	return Budgets{
		ArgoTries: tries10, ArgoEvery: every10,
		AppExistTries: tries10, AppExistEvery: every10,
		AppHealthTries: tries10, AppHealthEvery: every10,
		DNSTries: tries5, DNSEvery: every5,
	}
}

// Deps are the collaborators of Run.
type Deps struct {
	Cluster LocalCluster                                        // nil unless Options.Local
	Prepare func(ctx context.Context) error                     // flattened kubeconfig, target.json check, main.tf.json
	Engine  terraform.Engine                                    //
	NewKube func() (kube.Kube, error)                           // called after Prepare
	HTTPOK  func(ctx context.Context, url string) (bool, error) // one probe; an error means "not yet"
	Budgets Budgets                                             // zero value => DefaultBudgets()
	Logf    func(format string, args ...any)                    // nil => no-op
}

// Options select the run mode.
type Options struct {
	Local        bool
	Env          string // when set, passed as var "env" to every apply
	StateHasData bool   // the target had a non-empty state before this run
}

type runner struct {
	d Deps
	o Options
	b Budgets
	k kube.Kube
}

// Run executes the bootstrap order of ADR-046 §8.
func Run(ctx context.Context, d Deps, o Options) error {
	r := &runner{d: d, o: o, b: d.Budgets}
	if r.b == (Budgets{}) {
		r.b = DefaultBudgets()
	}
	if r.d.Logf == nil {
		r.d.Logf = func(string, ...any) {}
	}

	if o.Local {
		if err := r.ensureCluster(ctx); err != nil {
			return err
		}
	}
	if err := d.Prepare(ctx); err != nil {
		return fmt.Errorf("prepare: %w", err)
	}
	if err := d.Engine.Init(ctx); err != nil {
		return fmt.Errorf("init: %w", err)
	}
	k, err := d.NewKube()
	if err != nil {
		return fmt.Errorf("kubernetes client: %w", err)
	}
	r.k = k

	// One snapshot feeds both gates (ADR §4 state gates).
	addrs, err := d.Engine.StateList(ctx)
	if err != nil {
		return fmt.Errorf("state list: %w", err)
	}
	has := make(map[string]bool, len(addrs))
	for _, a := range addrs {
		has[a] = true
	}

	if !has[addrArgoHelm] {
		if err := r.apply(ctx, "argocd", stage(false)); err != nil {
			return err
		}
	}
	if !has[addrArgoRoot] {
		if err := r.apply(ctx, "argocd-root", stage(true)); err != nil {
			return err
		}
	}

	healthy, err := r.pocketIDHealthy(ctx)
	if err != nil {
		return err
	}
	if !healthy {
		if err := r.waitPocketID(ctx); err != nil {
			return err
		}
	}
	if err := r.waitMagicDNS(ctx); err != nil {
		return err
	}
	return r.apply(ctx, "final", nil)
}

func stage(rootApp bool) map[string]string {
	root := "false"
	if rootApp {
		root = "true"
	}
	return map[string]string{
		"argocd_root_app_enabled": root,
		"coder_enabled":           "false",
	}
}

func (r *runner) ensureCluster(ctx context.Context) error {
	if r.d.Cluster == nil {
		return errors.New("local mode requires a cluster implementation")
	}
	ok, err := r.d.Cluster.Exists(ctx)
	if err != nil {
		return fmt.Errorf("check cluster: %w", err)
	}
	if ok {
		return nil
	}
	if r.o.StateHasData {
		return ErrOrphanedState
	}
	if err := r.d.Cluster.Create(ctx); err != nil {
		return fmt.Errorf("create cluster: %w", err)
	}
	return nil
}

func (r *runner) apply(ctx context.Context, name string, staged map[string]string) error {
	vars := make(map[string]string, len(staged)+1)
	for k, v := range staged {
		vars[k] = v
	}
	if r.o.Env != "" {
		vars["env"] = r.o.Env
	}
	if err := r.d.Engine.Apply(ctx, vars); err != nil {
		return fmt.Errorf("apply (%s): %w", name, err)
	}
	return nil
}

func (r *runner) pocketIDHealthy(ctx context.Context) (bool, error) {
	status, found, err := r.k.AppHealth(ctx, pocketIDApp)
	if err != nil {
		return false, err
	}
	return found && status == "Healthy", nil
}

// waitPocketID implements ADR §8 steps 8-9: wait for argocd-server (re-checking
// Pocket ID health on every loop), then for the Application to exist and be Healthy.
func (r *runner) waitPocketID(ctx context.Context) error {
	healthy := false
	err := kube.Poll(ctx, r.b.ArgoTries, r.b.ArgoEvery, func() (bool, error) {
		h, err := r.pocketIDHealthy(ctx)
		if err != nil {
			return false, err
		}
		if h {
			healthy = true
			return true, nil
		}
		return r.k.DeploymentAvailable(ctx, "argocd", "argocd-server")
	})
	if err != nil {
		return fmt.Errorf("waiting for argocd-server: %w", err)
	}
	if healthy {
		return nil
	}

	err = kube.Poll(ctx, r.b.AppExistTries, r.b.AppExistEvery, func() (bool, error) {
		_, found, err := r.k.AppHealth(ctx, pocketIDApp)
		return found, err
	})
	if err != nil {
		return fmt.Errorf("waiting for application %s: %w", pocketIDApp, err)
	}
	err = kube.Poll(ctx, r.b.AppHealthTries, r.b.AppHealthEvery, func() (bool, error) { return r.pocketIDHealthy(ctx) })
	if err != nil {
		return fmt.Errorf("waiting for application %s health: %w", pocketIDApp, err)
	}
	return nil
}

// waitMagicDNS implements ADR §8 step 10: poll the Pocket ID public URL.
func (r *runner) waitMagicDNS(ctx context.Context) error {
	url, found, err := r.k.ConfigMapValue(ctx, "pocket-id", "pocket-id-public", "APP_URL")
	if err != nil {
		return err
	}
	if !found || url == "" {
		return errors.New("ConfigMap pocket-id/pocket-id-public has no APP_URL: Layer 3 (Pocket ID public URL) is not configured")
	}
	err = kube.Poll(ctx, r.b.DNSTries, r.b.DNSEvery, func() (bool, error) {
		ok, err := r.d.HTTPOK(ctx, url)
		if err != nil {
			r.d.Logf("waiting for %s: %v", url, err)
			return false, nil
		}
		return ok, nil
	})
	if err != nil {
		return fmt.Errorf("waiting for MagicDNS %s (is this host on the tailnet?): %w", url, err)
	}
	return nil
}
