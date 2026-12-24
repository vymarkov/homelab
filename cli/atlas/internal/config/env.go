package config

import (
	"fmt"
	"os"
	"strings"
)

// ResolveEnv picks the Terraform env value: flag → ATLAS_ENV → module.env;
// for local targets only, when still unset: ENV → DEVPOD_WORKSPACE_ID (when
// DEVPOD=true) → HOSTNAME (ADR-046 §3).
func ResolveEnv(local bool, flagEnv string, c *Config, environ []string) (string, error) {
	if v := ExplicitEnv(flagEnv, c, environ); v != "" {
		return v, nil
	}
	if !local {
		return "", fmt.Errorf("module.env must be set in atlas.yaml for non-local targets (or pass --env)")
	}
	if v := envValue(environ, "ENV"); v != "" {
		return v, nil
	}
	if envValue(environ, "DEVPOD") == "true" {
		if v := envValue(environ, "DEVPOD_WORKSPACE_ID"); v != "" {
			return v, nil
		}
	}
	host, err := os.Hostname()
	if err != nil {
		return "", fmt.Errorf("derive env from HOSTNAME: %w", err)
	}
	if host == "" {
		return "", fmt.Errorf("derive env: empty HOSTNAME")
	}
	return host, nil
}

// ExplicitEnv returns the env the user chose (--env, ATLAS_ENV or module.env),
// or "" when ResolveEnv would have to derive it from ENV, DEVPOD_WORKSPACE_ID
// or HOSTNAME.
func ExplicitEnv(flagEnv string, c *Config, environ []string) string {
	if flagEnv != "" {
		return flagEnv
	}
	if v := envValue(environ, "ATLAS_ENV"); v != "" {
		return v
	}
	if v, ok := c.Module["env"].(string); ok && v != "" {
		return v
	}
	return ""
}

func envValue(environ []string, key string) string {
	prefix := key + "="
	for _, e := range environ {
		if strings.HasPrefix(e, prefix) {
			return e[len(prefix):]
		}
	}
	return ""
}
