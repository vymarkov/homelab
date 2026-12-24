//go:build unix

// Package lock provides per-target advisory file locking via flock.
package lock

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"

	"golang.org/x/sys/unix"
)

// ErrHeld is returned when another holder has the lock.
var ErrHeld = errors.New("another atlas process holds this target")

// Acquire takes an exclusive, non-blocking advisory lock on the file at path
// (creating it, mode 0600, and its parent dir mode 0700 if needed).
// The returned release func unlocks and closes the file and is safe to call
// more than once. The lock is also released by the OS when the process exits.
func Acquire(path string) (release func(), err error) {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, fmt.Errorf("create parent dir: %w", err)
	}

	f, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY, 0600)
	if err != nil {
		return nil, fmt.Errorf("open lock file: %w", err)
	}

	if err := unix.Flock(int(f.Fd()), unix.LOCK_EX|unix.LOCK_NB); err != nil {
		f.Close()
		if err == unix.EWOULDBLOCK || err == unix.EAGAIN {
			return nil, fmt.Errorf("%w (lock file %s)", ErrHeld, path)
		}
		return nil, fmt.Errorf("flock: %w", err)
	}

	once := sync.OnceFunc(func() {
		unix.Flock(int(f.Fd()), unix.LOCK_UN)
		f.Close()
	})

	return once, nil
}
