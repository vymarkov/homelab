package bootstrap

import (
	"context"
	"errors"
	"fmt"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/vymarkov/homelab/cli/atlas/internal/kube"
)

type log struct{ lines []string }

func (l *log) add(format string, args ...any) {
	l.lines = append(l.lines, fmt.Sprintf(format, args...))
}

// only keeps the entries that describe stage transitions (not every poll).
func (l *log) stages() []string {
	var out []string
	for _, s := range l.lines {
		for _, p := range []string{"cluster.", "prepare", "init", "state.list", "apply", "configmap", "http "} {
			if strings.HasPrefix(s, p) {
				out = append(out, s)
				break
			}
		}
	}
	return out
}

func (l *log) count(prefix string) int {
	n := 0
	for _, s := range l.lines {
		if strings.HasPrefix(s, prefix) {
			n++
		}
	}
	return n
}

type fakeCluster struct {
	l      *log
	exists bool
}

func (f *fakeCluster) Exists(context.Context) (bool, error) {
	f.l.add("cluster.exists")
	return f.exists, nil
}
func (f *fakeCluster) Create(context.Context) error { f.l.add("cluster.create"); return nil }

type fakeEngine struct {
	l        *log
	state    []string
	applyErr error
}

func (f *fakeEngine) Init(context.Context) error { f.l.add("init"); return nil }
func (f *fakeEngine) StateList(context.Context) ([]string, error) {
	f.l.add("state.list")
	return f.state, nil
}
func (f *fakeEngine) Apply(_ context.Context, vars map[string]string) error {
	keys := make([]string, 0, len(vars))
	for k := range vars {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	parts := make([]string, 0, len(keys))
	for _, k := range keys {
		parts = append(parts, k+"="+vars[k])
	}
	f.l.add("apply{%s}", strings.Join(parts, ","))
	return f.applyErr
}
func (f *fakeEngine) Output(context.Context, string) (string, error) { return "", nil }

type health struct {
	status string
	found  bool
}

// fakeKube answers from scripts; the last entry of a script repeats forever.
type fakeKube struct {
	l      *log
	apps   []health
	deploy []bool
	cmURL  string
	cmOK   bool
	appErr error
	nApp   int
	nDep   int
}

func (f *fakeKube) DeploymentAvailable(context.Context, string, string) (bool, error) {
	f.l.add("deployment")
	i := min(f.nDep, len(f.deploy)-1)
	f.nDep++
	return f.deploy[i], nil
}
func (f *fakeKube) ConfigMapValue(_ context.Context, ns, name, key string) (string, bool, error) {
	f.l.add("configmap %s/%s/%s", ns, name, key)
	return f.cmURL, f.cmOK, nil
}
func (f *fakeKube) AppHealth(context.Context, string) (string, bool, error) {
	f.l.add("apphealth")
	if f.appErr != nil {
		return "", false, f.appErr
	}
	i := min(f.nApp, len(f.apps)-1)
	f.nApp++
	return f.apps[i].status, f.apps[i].found, nil
}

var _ kube.Kube = (*fakeKube)(nil)

const appURL = "https://pocket-id.example.ts.net"

func tiny() Budgets {
	return Budgets{
		ArgoTries: 5, ArgoEvery: time.Nanosecond,
		AppExistTries: 5, AppExistEvery: time.Nanosecond,
		AppHealthTries: 5, AppHealthEvery: time.Nanosecond,
		DNSTries: 3, DNSEvery: time.Nanosecond,
	}
}

type rig struct {
	l   *log
	c   *fakeCluster
	e   *fakeEngine
	k   *fakeKube
	d   Deps
	ok  func(context.Context, string) (bool, error)
	err error
}

func newRig() *rig {
	l := &log{}
	r := &rig{l: l, c: &fakeCluster{l: l}, e: &fakeEngine{l: l}}
	r.k = &fakeKube{l: l, apps: []health{{"", false}}, deploy: []bool{true}, cmURL: appURL, cmOK: true}
	r.ok = func(_ context.Context, url string) (bool, error) { l.add("http %s", url); return true, nil }
	return r
}

func (r *rig) run(o Options) error {
	r.d = Deps{
		Cluster: r.c,
		Prepare: func(context.Context) error { r.l.add("prepare"); return nil },
		Engine:  r.e,
		NewKube: func() (kube.Kube, error) { return r.k, nil },
		HTTPOK:  func(ctx context.Context, u string) (bool, error) { return r.ok(ctx, u) },
		Budgets: tiny(),
	}
	if !o.Local {
		r.d.Cluster = nil
	}
	return Run(context.Background(), r.d, o)
}

const (
	stageOff = "apply{argocd_root_app_enabled=false,coder_enabled=false}"
	stageOn  = "apply{argocd_root_app_enabled=true,coder_enabled=false}"
)

func equal(t *testing.T, got, want []string) {
	t.Helper()
	if strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Fatalf("stage log mismatch\n got:\n  %s\nwant:\n  %s", strings.Join(got, "\n  "), strings.Join(want, "\n  "))
	}
}

func TestFreshRunStageOrder(t *testing.T) {
	r := newRig()
	// Application appears and becomes Healthy only after argocd-server is up.
	r.k.apps = []health{{"", false}, {"", false}, {"", false}, {"Progressing", true}, {"Progressing", true}, {"Healthy", true}}
	r.k.deploy = []bool{false, true}
	if err := r.run(Options{Local: true}); err != nil {
		t.Fatal(err)
	}
	equal(t, r.l.stages(), []string{
		"cluster.exists", "cluster.create", "prepare", "init", "state.list",
		stageOff, stageOn,
		"configmap pocket-id/pocket-id-public/APP_URL", "http " + appURL,
		"apply{}",
	})
	if r.l.count("deployment") < 2 {
		t.Error("argocd-server should have been polled until Available")
	}
}

func TestResumeSkipsAppliedGates(t *testing.T) {
	r := newRig()
	r.e.state = []string{"module.k8s.helm_release.argocd[0]"}
	r.k.apps = []health{{"Healthy", true}}
	if err := r.run(Options{}); err != nil {
		t.Fatal(err)
	}
	equal(t, r.l.stages(), []string{"prepare", "init", "state.list", stageOn,
		"configmap pocket-id/pocket-id-public/APP_URL", "http " + appURL, "apply{}"})
}

func TestBothGatesPresentSkipsStagedApplies(t *testing.T) {
	r := newRig()
	r.e.state = []string{"module.k8s.helm_release.argocd[0]", "module.k8s.kubernetes_manifest.argocd_root[0]"}
	r.k.apps = []health{{"Healthy", true}}
	if err := r.run(Options{}); err != nil {
		t.Fatal(err)
	}
	equal(t, r.l.stages(), []string{"prepare", "init", "state.list",
		"configmap pocket-id/pocket-id-public/APP_URL", "http " + appURL, "apply{}"})
}

func TestAlreadyHealthySkipsArgoWaits(t *testing.T) {
	r := newRig()
	r.k.apps = []health{{"Healthy", true}}
	if err := r.run(Options{}); err != nil {
		t.Fatal(err)
	}
	if r.l.count("deployment") != 0 {
		t.Error("argocd-server must not be polled when the app is already Healthy")
	}
}

func TestHealthBecomesHealthyDuringArgoWaitStopsEarly(t *testing.T) {
	r := newRig()
	r.k.apps = []health{{"", false}, {"", false}, {"Healthy", true}}
	r.k.deploy = []bool{false}
	if err := r.run(Options{}); err != nil {
		t.Fatal(err)
	}
	if r.l.count("http") != 1 {
		t.Error("expected to continue to the MagicDNS wait")
	}
}

func TestAppBecomesHealthyAfterArgoServerAvailable(t *testing.T) {
	// argocd-server is Available immediately but the app is still Progressing for a while:
	// the argocd-server wait must end on Available, then the health wait must run.
	r := newRig()
	r.k.apps = []health{{"", false}, {"", false}, {"Progressing", true}, {"Progressing", true}, {"Healthy", true}}
	r.k.deploy = []bool{true}
	if err := r.run(Options{}); err != nil {
		t.Fatalf("run: %v", err)
	}
}

func TestAppNeverAppearsNamesStage(t *testing.T) {
	r := newRig()
	r.k.apps = []health{{"", false}}
	r.k.deploy = []bool{true}
	err := r.run(Options{})
	if err == nil || !strings.Contains(err.Error(), "waiting for application platform-pocket-id:") {
		t.Fatalf("err = %v; want the application-exists stage named", err)
	}
	if r.l.count("apply{}") != 0 {
		t.Error("no final apply after a failed wait")
	}
}

func TestAppNeverHealthyNamesStage(t *testing.T) {
	r := newRig()
	r.k.apps = []health{{"", false}, {"", false}, {"Progressing", true}}
	r.k.deploy = []bool{true}
	err := r.run(Options{})
	if err == nil || !strings.Contains(err.Error(), "health") {
		t.Fatalf("err = %v; want the health stage named", err)
	}
}

func TestArgoWaitTimeoutNamesStage(t *testing.T) {
	r := newRig()
	r.k.deploy = []bool{false}
	err := r.run(Options{})
	if err == nil || !strings.Contains(err.Error(), "waiting for argocd-server") || !strings.Contains(err.Error(), "timed out after 5 attempts") {
		t.Fatalf("err = %v", err)
	}
}

func TestKubeErrorsSurface(t *testing.T) {
	r := newRig()
	r.k.appErr = errors.New("connection refused")
	err := r.run(Options{})
	if err == nil || !strings.Contains(err.Error(), "connection refused") {
		t.Fatalf("err = %v; want the API error returned", err)
	}
}

func TestOrphanedStateRefusesToCreate(t *testing.T) {
	r := newRig()
	err := r.run(Options{Local: true, StateHasData: true})
	if !errors.Is(err, ErrOrphanedState) {
		t.Fatalf("err = %v; want ErrOrphanedState", err)
	}
	equal(t, r.l.stages(), []string{"cluster.exists"})
}

func TestExistingClusterIsReusedEvenWithState(t *testing.T) {
	r := newRig()
	r.c.exists = true
	r.k.apps = []health{{"Healthy", true}}
	r.e.state = []string{"module.k8s.helm_release.argocd[0]", "module.k8s.kubernetes_manifest.argocd_root[0]"}
	if err := r.run(Options{Local: true, StateHasData: true}); err != nil {
		t.Fatal(err)
	}
	if r.l.count("cluster.create") != 0 {
		t.Error("an existing cluster must be reused")
	}
}

func TestNotLocalSkipsClusterStep(t *testing.T) {
	r := newRig()
	r.k.apps = []health{{"Healthy", true}}
	if err := r.run(Options{}); err != nil {
		t.Fatal(err)
	}
	if r.l.count("cluster.") != 0 {
		t.Error("cluster step must be skipped")
	}
}

func TestEnvIsAddedToEveryApply(t *testing.T) {
	r := newRig()
	r.k.apps = []health{{"Healthy", true}}
	if err := r.run(Options{Env: "sandbox"}); err != nil {
		t.Fatal(err)
	}
	var applies []string
	for _, s := range r.l.lines {
		if strings.HasPrefix(s, "apply") {
			applies = append(applies, s)
		}
	}
	if len(applies) != 3 {
		t.Fatalf("applies = %v; want 3", applies)
	}
	for _, a := range applies {
		if !strings.Contains(a, "env=sandbox") {
			t.Errorf("apply %q lacks env=sandbox", a)
		}
	}
}

func TestMissingAppURLFailsWithLayer3Hint(t *testing.T) {
	r := newRig()
	r.k.apps = []health{{"Healthy", true}}
	r.k.cmOK = false
	err := r.run(Options{})
	if err == nil || !strings.Contains(err.Error(), "Layer 3") || !strings.Contains(err.Error(), "pocket-id-public") {
		t.Fatalf("err = %v", err)
	}
}

func TestDNSProbeErrorsAreNotFatalButTimeoutIs(t *testing.T) {
	r := newRig()
	r.k.apps = []health{{"Healthy", true}}
	calls := 0
	r.ok = func(context.Context, string) (bool, error) {
		calls++
		if calls < 3 {
			return false, errors.New("no such host")
		}
		return true, nil
	}
	if err := r.run(Options{}); err != nil {
		t.Fatalf("probe errors must be retried: %v", err)
	}

	r = newRig()
	r.k.apps = []health{{"Healthy", true}}
	r.ok = func(context.Context, string) (bool, error) { return false, nil }
	err := r.run(Options{})
	if err == nil || !strings.Contains(err.Error(), "MagicDNS") || !strings.Contains(err.Error(), "tailnet") {
		t.Fatalf("err = %v; want MagicDNS timeout mentioning the tailnet", err)
	}
}

func TestApplyErrorIsWrappedAndStops(t *testing.T) {
	r := newRig()
	r.e.applyErr = errors.New("boom")
	err := r.run(Options{})
	if err == nil || !strings.Contains(err.Error(), "apply (argocd): boom") {
		t.Fatalf("err = %v", err)
	}
	if r.l.count("apply") != 1 {
		t.Error("must stop after the first failed apply")
	}
}
