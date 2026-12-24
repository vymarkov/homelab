package cmd

import (
	"errors"
	"fmt"
)

// ExitError is a typed error that carries an exit code.
type ExitError struct {
	Code int
	Err  error
}

// Error implements error.
func (e *ExitError) Error() string {
	if e.Err != nil {
		return e.Err.Error()
	}
	return fmt.Sprintf("exit %d", e.Code)
}

// Unwrap returns the wrapped error, if any.
func (e *ExitError) Unwrap() error {
	return e.Err
}

// Usage returns an ExitError with code 2 for usage errors.
func Usage(format string, args ...any) error {
	msg := fmt.Sprintf(format, args...)
	return &ExitError{Code: 2, Err: fmt.Errorf("%s", msg)}
}

// ExitCode extracts an exit code from an error.
// - nil => 0
// - *ExitError (via errors.As) => its Code
// - any other error => 1
func ExitCode(err error) int {
	if err == nil {
		return 0
	}
	var ee *ExitError
	if errors.As(err, &ee) {
		return ee.Code
	}
	return 1
}
