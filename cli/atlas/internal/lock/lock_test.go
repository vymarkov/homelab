package lock

import (
	"errors"
	"os"
	"testing"
)

func TestSecondAcquireFails(t *testing.T) {
	dir := t.TempDir()
	path := dir + "/lock"

	_, err := Acquire(path)
	if err != nil {
		t.Fatalf("first Acquire: %v", err)
	}

	_, err = Acquire(path)
	if err == nil {
		t.Fatal("expected second Acquire to fail")
	}
	if !errors.Is(err, ErrHeld) {
		t.Fatalf("expected ErrHeld, got: %v", err)
	}
}

func TestReleaseAllowsReacquire(t *testing.T) {
	dir := t.TempDir()
	path := dir + "/lock"

	release1, err := Acquire(path)
	if err != nil {
		t.Fatalf("first Acquire: %v", err)
	}

	release2, err := Acquire(path)
	if release2 != nil {
		release2() // should be nil; ignore if somehow not nil
	}
	if err == nil {
		t.Fatal("expected second Acquire to fail")
	}
	if !errors.Is(err, ErrHeld) {
		t.Fatalf("expected ErrHeld, got: %v", err)
	}

	release1()

	release3, err := Acquire(path)
	if err != nil {
		t.Fatalf("Acquire after release: %v", err)
	}
	release3()
}

func TestReleaseIsIdempotent(t *testing.T) {
	dir := t.TempDir()
	path := dir + "/lock"

	releaseA, err := Acquire(path)
	if err != nil {
		t.Fatalf("first Acquire: %v", err)
	}

	// releaseA releases the lock
	releaseA()

	// Acquire as B
	releaseB, err := Acquire(path)
	if err != nil {
		t.Fatalf("second Acquire: %v", err)
	}

	// Call releaseA again — must not panic
	releaseA()

	// A third Acquire should still fail because B holds it
	_, err = Acquire(path)
	if err == nil {
		t.Fatal("expected third Acquire to fail")
	}
	if !errors.Is(err, ErrHeld) {
		t.Fatalf("expected ErrHeld, got: %v", err)
	}

	releaseB()
}

func TestCreatesParentDir0700(t *testing.T) {
	dir := t.TempDir()
	subdir := dir + "/nested/deep"
	path := subdir + "/lock"

	_, err := Acquire(path)
	if err != nil {
		t.Fatalf("Acquire: %v", err)
	}

	info, err := os.Stat(dir + "/nested/deep")
	if err != nil {
		t.Fatalf("Stat parent dir: %v", err)
	}
	if info.Mode().Perm() != 0700 {
		t.Fatalf("parent dir mode = %04o, want 0700", info.Mode().Perm())
	}

	info, err = os.Stat(path)
	if err != nil {
		t.Fatalf("Stat lock file: %v", err)
	}
	if info.Mode().Perm() != 0600 {
		t.Fatalf("lock file mode = %04o, want 0600", info.Mode().Perm())
	}
}
