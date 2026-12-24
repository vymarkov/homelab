package secrets

import (
	"fmt"
	"strings"

	"github.com/getsops/sops/v3/decrypt"
	"gopkg.in/yaml.v3"
)

// sopsStore implements Store by decrypting a SOPS-encrypted YAML file.
type sopsStore struct {
	data map[string]any
}

// OpenSOPS reads and decrypts a SOPS-encrypted YAML file using the age key
// from SOPS_AGE_KEY or SOPS_AGE_KEY_FILE environment variables (sops handles
// the standard lookup chain automatically).
func OpenSOPS(file string) (Store, error) {
	bytes, err := decrypt.File(file, "yaml")
	if err != nil {
		return nil, fmt.Errorf("secrets: failed to decrypt %s: %w", file, err)
	}
	var data map[string]any
	if err := yaml.Unmarshal(bytes, &data); err != nil {
		return nil, fmt.Errorf("secrets: failed to unmarshal %s: %w", file, err)
	}
	return &sopsStore{data: data}, nil
}

// Lookup walks the dotted key through the decrypted map and returns the leaf
// string value. Returns found=false if the key doesn't exist.
func (s *sopsStore) Lookup(dotted string) (string, bool, error) {
	return lookupValue(s.data, dotted)
}

// LookupMap walks the dotted key to a map[string]any node and returns it as
// map[string]string. Returns found=false if the key doesn't exist or isn't a
// map.
func (s *sopsStore) LookupMap(dotted string) (map[string]string, bool, error) {
	segments := strings.Split(dotted, ".")
	current := any(s.data)
	for _, seg := range segments {
		mm, ok := current.(map[string]any)
		if !ok {
			return nil, false, fmt.Errorf("secrets: key %q is not a map at segment %q", dotted, seg)
		}
		val, ok := mm[seg]
		if !ok {
			return nil, false, nil
		}
		current = val
	}
	mm, ok := current.(map[string]any)
	if !ok {
		return nil, false, nil
	}
	out := make(map[string]string, len(mm))
	for k, v := range mm {
		s, ok := v.(string)
		if !ok {
			return nil, false, fmt.Errorf("secrets: value for %q.%s is not a string", dotted, k)
		}
		out[k] = s
	}
	return out, true, nil
}
