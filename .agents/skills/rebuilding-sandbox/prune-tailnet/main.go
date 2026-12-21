// Command prune-tailnet frees an environment's tailnet names after a rebuild.
// The old cluster's Tailscale proxies stay on the tailnet as offline devices
// named <app>-<env>, so the new proxies register as <app>-<env>-1 and
// `just provision` waits on a name nobody serves.
//
// Usage: <client id and secret on stdin, one per line> | go run . <env> [--apply]
//
// Without --apply it only prints the plan.
//
//	delete  offline <app>-<env> and <app>-<env>-N devices
//	rename  online <app>-<env>-N to <app>-<env> when no online <app>-<env> is left
//
// N is one digit, so env "sandbox" never matches "<app>-homelab-sandbox-101".
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"regexp"
	"slices"
	"strings"
	"time"
)

const apiBase = "https://api.tailscale.com/api/v2"

var envNameRe = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]*[a-z0-9])?$`)

type device struct {
	ID     string `json:"id"`
	Name   string `json:"name"` // FQDN: <app>-<env>[-N].<tailnet>.ts.net
	Online bool   `json:"connectedToControl"`
}

type rename struct{ ID, From, To string }

func main() {
	if err := run(context.Background(), os.Stdin, os.Stdout, apiBase, os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "prune-tailnet:", err)
		os.Exit(1)
	}
}

func run(ctx context.Context, in io.Reader, out io.Writer, base string, args []string) error {
	if len(args) < 1 || len(args) > 2 || (len(args) == 2 && args[1] != "--apply") {
		return errors.New("usage: prune-tailnet <env> [--apply]")
	}
	env, apply := args[0], len(args) == 2
	if !envNameRe.MatchString(env) {
		return fmt.Errorf("bad env name: %s", env)
	}

	raw, err := io.ReadAll(in)
	if err != nil {
		return err
	}
	creds := strings.Split(strings.TrimRight(string(raw), "\r\n"), "\n")
	if len(creds) != 2 || strings.TrimSpace(creds[0]) == "" || strings.TrimSpace(creds[1]) == "" {
		return errors.New("Tailscale OAuth: pass the client ID and secret on stdin, one per line")
	}

	c := &client{base: base, hc: &http.Client{Timeout: 15 * time.Second}}
	if err := c.login(ctx, strings.TrimSpace(creds[0]), strings.TrimSpace(creds[1])); err != nil {
		return err
	}

	var list struct {
		Devices []device `json:"devices"`
	}
	if err := c.do(ctx, http.MethodGet, "/tailnet/-/devices?fields=all", nil, "", &list); err != nil {
		return err
	}
	stale, renames := plan(list.Devices, env)

	for _, d := range stale {
		if !apply {
			fmt.Fprintf(out, "would delete %s (offline)\n", d.Name)
			continue
		}
		if err := c.do(ctx, http.MethodDelete, "/device/"+url.PathEscape(d.ID), nil, "", nil); err != nil {
			return fmt.Errorf("delete %s: %w", d.Name, err)
		}
		fmt.Fprintf(out, "deleted %s\n", d.Name)
	}
	for _, r := range renames {
		if !apply {
			fmt.Fprintf(out, "would rename %s -> %s\n", r.From, r.To)
			continue
		}
		body, _ := json.Marshal(map[string]string{"name": r.To})
		if err := c.do(ctx, http.MethodPost, "/device/"+url.PathEscape(r.ID)+"/name", body, "application/json", nil); err != nil {
			return fmt.Errorf("rename %s: %w", r.From, err)
		}
		fmt.Fprintf(out, "renamed %s -> %s\n", r.From, r.To)
	}
	if len(stale) == 0 && len(renames) == 0 {
		fmt.Fprintf(out, "tailnet clean for %s\n", env)
	}
	return nil
}

// plan picks the <app>-<env>[-N] devices of one environment: the offline ones
// are deleted, an online <app>-<env>-N is renamed to <app>-<env> unless an
// online device already holds that name.
func plan(devices []device, env string) (stale []device, renames []rename) {
	match := regexp.MustCompile(`^[a-z0-9-]+-` + regexp.QuoteMeta(env) + `(-[1-9])?\.`)
	suffix := regexp.MustCompile(`-` + regexp.QuoteMeta(env) + `-[1-9]\.`)

	var online []device
	for _, d := range devices {
		switch {
		case !match.MatchString(d.Name):
		case d.Online:
			online = append(online, d)
		default:
			stale = append(stale, d)
		}
	}
	byName := func(a, b device) int { return strings.Compare(a.Name, b.Name) }
	slices.SortFunc(stale, byName)
	slices.SortFunc(online, byName)

	taken := map[string]bool{}
	for _, d := range online {
		if !suffix.MatchString(d.Name) {
			taken[d.Name] = true
		}
	}
	for _, d := range online {
		if !suffix.MatchString(d.Name) {
			continue
		}
		to := suffix.ReplaceAllString(d.Name, "-"+env+".")
		if taken[to] {
			continue
		}
		taken[to] = true
		renames = append(renames, rename{d.ID, d.Name, to})
	}
	return stale, renames
}

// client calls the Tailscale API. The token lives only in a request header:
// never in argv, a URL or the output.
type client struct {
	base, token string
	hc          *http.Client
}

func (c *client) login(ctx context.Context, id, secret string) error {
	form := url.Values{"grant_type": {"client_credentials"}, "client_id": {id}, "client_secret": {secret}}
	var tok struct {
		AccessToken string `json:"access_token"`
	}
	if err := c.do(ctx, http.MethodPost, "/oauth/token", []byte(form.Encode()), "application/x-www-form-urlencoded", &tok); err != nil {
		return fmt.Errorf("Tailscale OAuth: %w", err)
	}
	if tok.AccessToken == "" {
		return errors.New("Tailscale OAuth: no access token")
	}
	c.token = tok.AccessToken
	return nil
}

func (c *client) do(ctx context.Context, method, path string, body []byte, contentType string, out any) error {
	req, err := http.NewRequestWithContext(ctx, method, c.base+path, bytes.NewReader(body))
	if err != nil {
		return err
	}
	if contentType != "" {
		req.Header.Set("Content-Type", contentType)
	}
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}
	resp, err := c.hc.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode/100 != 2 {
		reason, _ := io.ReadAll(io.LimitReader(resp.Body, 200))
		return fmt.Errorf("%s %s: HTTP %d %s", method, strings.SplitN(path, "?", 2)[0], resp.StatusCode, bytes.TrimSpace(reason))
	}
	if out == nil {
		return nil
	}
	return json.NewDecoder(resp.Body).Decode(out)
}
