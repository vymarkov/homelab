package config

import (
	"bytes"
	"fmt"
	"os"

	"gopkg.in/yaml.v3"
)

// Config represents the full atlas.yaml configuration.
type Config struct {
	Version int            `yaml:"version"`
	Target  Target         `yaml:"target"`
	Secrets Secrets        `yaml:"secrets"`
	State   State          `yaml:"state"`
	CoreDNS CoreDNS        `yaml:"coredns"`
	Module  map[string]any `yaml:"module"`
}

// Target holds cluster target settings.
type Target struct {
	K3dName string `yaml:"k3d_name"`
}

// Secrets holds secret-store configuration and the key map.
type Secrets struct {
	Provider string              `yaml:"provider"`
	File     string              `yaml:"file"`
	Map      map[string]MapEntry `yaml:"map"`
}

// MapEntry represents a single entry in secrets.map.
type MapEntry struct {
	Key string
	// HasDefault is true when the entry sets `default`, including `default: null`.
	// Default is nil for `default: null`.
	HasDefault bool
	Default    *string
	Sensitive  bool
}

// UnmarshalYAML implements yaml.v3.Unmarshaler for MapEntry.
// A scalar node is a bare key string (Sensitive defaults to true).
// A mapping node decodes key/default/sensitive; any other field is an error.
func (m *MapEntry) UnmarshalYAML(node *yaml.Node) error {
	switch node.Kind {
	case yaml.ScalarNode:
		var s string
		if err := node.Decode(&s); err != nil {
			return err
		}
		*m = MapEntry{Key: s, Sensitive: true}
		return nil
	case yaml.MappingNode:
		out := MapEntry{Sensitive: true}
		for i := 0; i+1 < len(node.Content); i += 2 {
			k, v := node.Content[i], node.Content[i+1]
			switch k.Value {
			case "key":
				if err := v.Decode(&out.Key); err != nil {
					return err
				}
			case "default":
				out.HasDefault = true
				if v.Tag != "!!null" {
					var d string
					if err := v.Decode(&d); err != nil {
						return err
					}
					out.Default = &d
				}
			case "sensitive":
				if err := v.Decode(&out.Sensitive); err != nil {
					return err
				}
			default:
				return fmt.Errorf("line %d: secrets.map entry has unknown field %q", k.Line, k.Value)
			}
		}
		if out.Key == "" {
			return fmt.Errorf("line %d: secrets.map entry is missing 'key'", node.Line)
		}
		*m = out
		return nil
	}
	return fmt.Errorf("line %d: secrets.map entry must be a string or a mapping", node.Line)
}

// State holds state-backend configuration.
type State struct {
	Backend string `yaml:"backend"`
}

// CoreDNS holds CoreDNS configuration.
type CoreDNS struct {
	Enabled      bool   `yaml:"enabled"`
	NameserverIP string `yaml:"nameserver_ip"`
}

// Load reads and decodes an atlas.yaml file from the given path.
func Load(path string) (*Config, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var cfg Config
	dec := yaml.NewDecoder(bytes.NewReader(data))
	dec.KnownFields(true)
	if err := dec.Decode(&cfg); err != nil {
		return nil, err
	}
	return &cfg, nil
}

// Validate checks invariants on the config.
func (c *Config) Validate() error {
	if c.Version != 1 {
		return fmt.Errorf("atlas.yaml: unsupported version %d; expected 1", c.Version)
	}
	if c.Secrets.Provider != "sops" {
		return fmt.Errorf("atlas.yaml: secrets.provider must be %q", "sops")
	}
	if c.State.Backend != "" && c.State.Backend != "local" {
		return fmt.Errorf("atlas.yaml: state.backend %q is not supported in this version", c.State.Backend)
	}
	return nil
}
