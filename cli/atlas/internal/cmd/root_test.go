package cmd

import (
	"bytes"
	"testing"
)

func TestRootVersionFlag(t *testing.T) {
	root := NewRoot("dev")
	root.Use = "atlas"

	root.SetArgs([]string{"--version"})
	var buf bytes.Buffer
	root.SetOut(&buf)

	if err := root.Execute(); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}

	got := buf.String()
	want := "atlas version dev\n"
	if got != want {
		t.Errorf("version output = %q, want %q", got, want)
	}
}
