// Package atlaserr defines typed errors for the atlas CLI (ADR-046).
package atlaserr

import "fmt"

// ToolError is the standard failure shape for external tool operations.
type ToolError struct {
	Tool      string
	Operation string
	Cause     error
	Hint      string
}

func (e *ToolError) Error() string {
	if e.Hint != "" {
		return fmt.Sprintf("%s %s: %v (%s)", e.Tool, e.Operation, e.Cause, e.Hint)
	}
	return fmt.Sprintf("%s %s: %v", e.Tool, e.Operation, e.Cause)
}

func (e *ToolError) Unwrap() error { return e.Cause }

// New builds a ToolError.
func New(tool, operation string, cause error, hint string) *ToolError {
	return &ToolError{Tool: tool, Operation: operation, Cause: cause, Hint: hint}
}
