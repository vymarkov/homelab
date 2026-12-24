package cmd

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"time"
)

// RepoRoot walks up from start until it finds a directory containing .git
// (file or directory) or atlas.yaml. Returns the absolute path of that
// directory, or an error if none is found.
func RepoRoot(start string) (string, error) {
	dir, err := filepath.Abs(start)
	if err != nil {
		return "", err
	}
	for {
		for _, name := range []string{".git", "atlas.yaml"} {
			_, err := os.Stat(filepath.Join(dir, name))
			if err == nil {
				return dir, nil
			}
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	return "", fmt.Errorf("not inside the repository (no .git or atlas.yaml found above %s)", start)
}

// StateHasData reports whether <dir>/terraform.tfstate exists and contains
// a non-empty "resources" array.
func StateHasData(dir string) bool {
	path := filepath.Join(dir, "terraform.tfstate")
	data, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	var state struct {
		Resources []json.RawMessage `json:"resources"`
	}
	if err := json.Unmarshal(data, &state); err != nil {
		return false
	}
	return len(state.Resources) > 0
}

// HTTPProbe performs a GET to url and returns true for 200/302/204.
// The client does NOT follow redirects. The 90s timeout outlasts the first
// handshake, where Tailscale fetches the Let's Encrypt cert (dns-01, ~35-60s);
// a shorter timeout cancels that fetch on every attempt.
func HTTPProbe(ctx context.Context, url string) (bool, error) {
	client := &http.Client{
		Timeout: 90 * time.Second,
		Transport: &http.Transport{
			TLSClientConfig:   &tls.Config{InsecureSkipVerify: true}, // like `curl -k`: the tailnet cert is checked elsewhere
			DisableKeepAlives: true,
		},
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return false, err
	}
	resp, err := client.Do(req)
	if err != nil {
		return false, err
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, resp.Body)

	switch resp.StatusCode {
	case http.StatusOK, http.StatusFound, http.StatusNoContent:
		return true, nil
	default:
		return false, nil
	}
}
