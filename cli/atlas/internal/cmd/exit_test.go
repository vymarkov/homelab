package cmd

import (
	"errors"
	"fmt"
	"testing"
)

func TestExitCode(t *testing.T) {
	tests := []struct {
		name string
		err  error
		want int
	}{
		{"nil", nil, 0},
		{"Usage returns code 2", Usage("something"), 2},
		{"plain error returns 1", errors.New("boom"), 1},
		{"wrapped ExitError returns its code", fmt.Errorf("outer: %w", &ExitError{Code: 42}), 42},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got := ExitCode(tt.err)
			if got != tt.want {
				t.Errorf("ExitCode(%v) = %d, want %d", tt.err, got, tt.want)
			}
		})
	}
}

func TestExitErrorUnwrap(t *testing.T) {
	inner := errors.New("inner")
	ee := &ExitError{Code: 1, Err: inner}
	if ee.Unwrap() != inner {
		t.Error("Unwrap() should return the wrapped error")
	}
	if !errors.Is(ee, inner) {
		t.Error("errors.Is should find the inner error")
	}
}

func TestExitErrorError(t *testing.T) {
	ee := &ExitError{Code: 1}
	if got := ee.Error(); got != "exit 1" {
		t.Errorf("Error() = %q, want %q", got, "exit 1")
	}
	ee2 := &ExitError{Code: 2, Err: errors.New("bad")}
	if got := ee2.Error(); got != "bad" {
		t.Errorf("Error() = %q, want %q", got, "bad")
	}
}
