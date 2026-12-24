package secrets

import (
	"fmt"
	"sort"
	"strings"

	"github.com/vymarkov/homelab/cli/atlas/internal/config"
)

// Store is the interface for looking up a secret by dotted key.
type Store interface {
	Lookup(dotted string) (string, bool, error)
}

// MapLookuper is an optional interface for stores that can return nested maps.
type MapLookuper interface {
	LookupMap(dotted string) (map[string]string, bool, error)
}

// Resolved holds the result of resolving a single MapEntry.
type Resolved struct {
	Name      string
	Value     string
	Sensitive bool
	Null      bool
}

// Resolve resolves every secrets.map entry against the store. The map name is
// the module input; entry.Key is the dotted path in the store. Entries are
// processed in sorted name order. A missing or empty value falls back to the
// entry's default; without one the error names the input and the key, never a value.
func Resolve(s Store, m map[string]config.MapEntry) ([]Resolved, error) {
	names := make([]string, 0, len(m))
	for n := range m {
		names = append(names, n)
	}
	sort.Strings(names)

	out := make([]Resolved, 0, len(names))
	for _, name := range names {
		e := m[name]
		value, found, err := s.Lookup(e.Key)
		if err != nil {
			return nil, fmt.Errorf("secrets.map %q (key %q): %w", name, e.Key, err)
		}
		switch {
		case found && value != "":
			out = append(out, Resolved{Name: name, Value: value, Sensitive: e.Sensitive})
		case e.HasDefault && e.Default == nil:
			out = append(out, Resolved{Name: name, Sensitive: e.Sensitive, Null: true})
		case e.HasDefault:
			out = append(out, Resolved{Name: name, Value: *e.Default, Sensitive: e.Sensitive})
		case found:
			return nil, fmt.Errorf("secrets.map %q: key %q is empty and has no default", name, e.Key)
		default:
			return nil, fmt.Errorf("secrets.map %q: key %q not found and has no default", name, e.Key)
		}
	}
	return out, nil
}

// lookupValue walks dotted segments through a nested map[string]any, returning
// the leaf value as a string. Returns empty string and found=false if the key
// doesn't exist. Returns an error if the leaf is not a string.
func lookupValue(m map[string]any, dotted string) (string, bool, error) {
	segments := strings.Split(dotted, ".")
	current := any(m)
	for _, seg := range segments {
		mm, ok := current.(map[string]any)
		if !ok {
			return "", false, fmt.Errorf("secrets: key %q is not a map at segment %q", dotted, seg)
		}
		val, ok := mm[seg]
		if !ok {
			return "", false, nil
		}
		current = val
	}
	s, ok := current.(string)
	if !ok {
		return "", false, fmt.Errorf("secrets: key %q is not a string", dotted)
	}
	return s, true, nil
}
