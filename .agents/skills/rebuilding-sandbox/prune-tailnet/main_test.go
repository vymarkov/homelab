package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"sync"
	"testing"
)

func TestPlan(t *testing.T) {
	const tn = ".tail1.ts.net"
	devs := []device{
		{"1", "argocd-sandbox" + tn, false},             // stale: delete
		{"2", "argocd-sandbox-1" + tn, true},            // online suffix, plain is stale: rename
		{"3", "grafana-sandbox" + tn, true},             // online plain: keep
		{"4", "grafana-sandbox-1" + tn, true},           // online plain exists: keep both
		{"5", "argocd-homelab-sandbox-101" + tn, false}, // other env: untouched
		{"6", "argocd-sandbox-12" + tn, false},          // two digits: not ours
		{"7", "laptop" + tn, true},                      // unrelated
	}
	stale, renames := plan(devs, "sandbox")

	var gotStale []string
	for _, d := range stale {
		gotStale = append(gotStale, d.ID)
	}
	if !slices.Equal(gotStale, []string{"1"}) {
		t.Errorf("stale = %v, want [1]", gotStale)
	}
	want := []rename{{"2", "argocd-sandbox-1" + tn, "argocd-sandbox" + tn}}
	if !slices.Equal(renames, want) {
		t.Errorf("renames = %v, want %v", renames, want)
	}
}

func TestPlanOtherEnvIsNotMatchedBySuffix(t *testing.T) {
	devs := []device{{"1", "argocd-homelab-sandbox-101.tail1.ts.net", false}}
	stale, renames := plan(devs, "sandbox")
	if len(stale)+len(renames) != 0 {
		t.Fatalf("env sandbox touched %v %v", stale, renames)
	}
	stale, _ = plan(devs, "homelab-sandbox-101")
	if len(stale) != 1 {
		t.Fatalf("env homelab-sandbox-101 should match its own device, got %v", stale)
	}
}

func fakeAPI(t *testing.T, devs []device) (*httptest.Server, *[]string) {
	t.Helper()
	var mu sync.Mutex
	var calls []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		switch {
		case r.URL.Path == "/oauth/token":
			r.ParseForm()
			if r.PostForm.Get("client_id") != "id" || r.PostForm.Get("client_secret") != "secret" {
				http.Error(w, "bad", http.StatusUnauthorized)
				return
			}
			fmt.Fprint(w, `{"access_token":"tok"}`)
			return
		case r.Header.Get("Authorization") != "Bearer tok":
			http.Error(w, "no token", http.StatusUnauthorized)
		case r.Method == http.MethodGet && r.URL.Path == "/tailnet/-/devices":
			json.NewEncoder(w).Encode(map[string]any{"devices": devs})
		default:
			body, _ := io.ReadAll(r.Body)
			calls = append(calls, r.Method+" "+r.URL.Path+" "+string(body))
		}
	}))
	t.Cleanup(srv.Close)
	return srv, &calls
}

func TestRun(t *testing.T) {
	devs := []device{
		{"d1", "argocd-ws.t.ts.net", false},
		{"d2", "argocd-ws-1.t.ts.net", true},
	}
	cases := []struct {
		name      string
		args      []string
		wantOut   string
		wantCalls []string
	}{
		{"dry run", []string{"ws"},
			"would delete argocd-ws.t.ts.net (offline)\nwould rename argocd-ws-1.t.ts.net -> argocd-ws.t.ts.net\n", nil},
		{"apply", []string{"ws", "--apply"},
			"deleted argocd-ws.t.ts.net\nrenamed argocd-ws-1.t.ts.net -> argocd-ws.t.ts.net\n",
			[]string{"DELETE /device/d1 ", `POST /device/d2/name {"name":"argocd-ws.t.ts.net"}`}},
		{"nothing to do", []string{"other"}, "tailnet clean for other\n", nil},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			srv, calls := fakeAPI(t, devs)
			var out strings.Builder
			if err := run(context.Background(), strings.NewReader("id\nsecret\n"), &out, srv.URL, tc.args); err != nil {
				t.Fatal(err)
			}
			if out.String() != tc.wantOut {
				t.Errorf("output = %q, want %q", out.String(), tc.wantOut)
			}
			if !slices.Equal(*calls, tc.wantCalls) {
				t.Errorf("calls = %q, want %q", *calls, tc.wantCalls)
			}
		})
	}
}

func TestRunRejects(t *testing.T) {
	srv, _ := fakeAPI(t, nil)
	cases := []struct {
		name, stdin string
		args        []string
		want        string
	}{
		{"no env", "id\nsecret\n", nil, "usage"},
		{"bad env", "id\nsecret\n", []string{"Bad_Env"}, "bad env name"},
		{"unknown flag", "id\nsecret\n", []string{"ws", "--force"}, "usage"},
		{"one credential", "id\n", []string{"ws"}, "client ID and secret"},
		{"wrong secret", "id\nnope\n", []string{"ws"}, "HTTP 401"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			err := run(context.Background(), strings.NewReader(tc.stdin), new(strings.Builder), srv.URL, tc.args)
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("err = %v, want it to contain %q", err, tc.want)
			}
			if strings.Contains(err.Error(), "nope") {
				t.Fatalf("error leaks the secret: %v", err)
			}
		})
	}
}
