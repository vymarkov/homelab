package tools

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"

	"github.com/vymarkov/homelab/cli/atlas/internal/tools/pins"
)

var k3dBaseURL = "https://github.com/k3d-io/k3d/releases/download"
var k3dHashes = pins.K3dSHA256

var terraformBaseURL = "https://releases.hashicorp.com/terraform"

// downloadTerraformArchive fetches the release zip for the running platform.
// Test seam: tests override it to avoid the network.
var downloadTerraformArchive = func(ctx context.Context, version, platform string) ([]byte, error) {
	archiveName := strings.ReplaceAll(platform, "/", "_")
	url := fmt.Sprintf("%s/%s/terraform_%s_%s.zip", terraformBaseURL, version, version, archiveName)
	resp, err := http.DefaultClient.Do(reqWithContext(ctx, "GET", url))
	if err != nil {
		return nil, fmt.Errorf("download terraform: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("download terraform: HTTP %d", resp.StatusCode)
	}
	data, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, fmt.Errorf("read terraform archive: %w", err)
	}
	return data, nil
}

func VerifySHA256(data []byte, wantHex string) error {
	got := sha256.Sum256(data)
	gotHex := hex.EncodeToString(got[:])
	if gotHex != wantHex {
		return fmt.Errorf("checksum mismatch: got %s, want %s", gotHex, wantHex)
	}
	return nil
}

func Ensure(ctx context.Context, cacheDir, tool string) (string, error) {
	switch tool {
	case "k3d":
		return ensureK3d(ctx, cacheDir)
	case "terraform":
		return ensureTerraform(ctx, cacheDir)
	default:
		return "", fmt.Errorf("unknown tool: %s", tool)
	}
}

func ensureK3d(ctx context.Context, cacheDir string) (string, error) {
	version := pins.K3dVersion
	platform := runtime.GOOS + "/" + runtime.GOARCH
	wantHash, ok := k3dHashes[platform]
	if !ok {
		return "", fmt.Errorf("unsupported platform %s for k3d", platform)
	}

	cachePath := filepath.Join(cacheDir, "k3d-"+version)
	if info, err := os.Stat(cachePath); err == nil && info.Mode().IsRegular() {
		if err := os.Chmod(cachePath, 0755); err != nil {
			return "", fmt.Errorf("chmod cached k3d: %w", err)
		}
		return cachePath, nil
	}

	// k3d binary names don't include a slash: k3d-linux-amd64, not k3d-linux/amd64
	binaryName := strings.ReplaceAll(platform, "/", "-")
	url := k3dBaseURL + "/" + version + "/k3d-" + binaryName
	resp, err := http.DefaultClient.Do(reqWithContext(ctx, "GET", url))
	if err != nil {
		return "", fmt.Errorf("download k3d: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("download k3d: HTTP %d", resp.StatusCode)
	}

	data, err := io.ReadAll(resp.Body)
	if err != nil {
		return "", fmt.Errorf("read k3d binary: %w", err)
	}

	if err := VerifySHA256(data, wantHash); err != nil {
		return "", fmt.Errorf("verify k3d checksum: %w", err)
	}

	return writeExecutable(cacheDir, "k3d", cachePath, data)
}

func ensureTerraform(ctx context.Context, cacheDir string) (string, error) {
	version := pins.TerraformVersion
	platform := runtime.GOOS + "/" + runtime.GOARCH
	wantHash, ok := pins.TerraformSHA256[platform]
	if !ok {
		return "", fmt.Errorf("unsupported platform %s for terraform", platform)
	}

	cachePath := filepath.Join(cacheDir, "terraform-"+version)
	if info, err := os.Stat(cachePath); err == nil && info.Mode().IsRegular() {
		if err := os.Chmod(cachePath, 0755); err != nil {
			return "", fmt.Errorf("chmod cached terraform: %w", err)
		}
		return cachePath, nil
	}

	data, err := downloadTerraformArchive(ctx, version, platform)
	if err != nil {
		return "", err
	}

	if err := VerifySHA256(data, wantHash); err != nil {
		return "", fmt.Errorf("verify terraform checksum: %w", err)
	}

	bin, err := unzipEntry(data, "terraform")
	if err != nil {
		return "", fmt.Errorf("extract terraform: %w", err)
	}

	return writeExecutable(cacheDir, "terraform", cachePath, bin)
}

// unzipEntry returns the decompressed contents of the named file in a zip archive.
func unzipEntry(data []byte, name string) ([]byte, error) {
	zr, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		return nil, fmt.Errorf("open zip: %w", err)
	}
	for _, f := range zr.File {
		if f.Name != name {
			continue
		}
		rc, err := f.Open()
		if err != nil {
			return nil, fmt.Errorf("open %s: %w", name, err)
		}
		defer rc.Close()
		out, err := io.ReadAll(rc)
		if err != nil {
			return nil, fmt.Errorf("read %s: %w", name, err)
		}
		return out, nil
	}
	return nil, fmt.Errorf("%s not found in archive", name)
}

func reqWithContext(ctx context.Context, method, url string) *http.Request {
	req, _ := http.NewRequestWithContext(ctx, method, url, http.NoBody)
	return req
}

// writeExecutable writes data to dest (mode 0755) through a temp file in cacheDir
// and an atomic rename, so an interrupted run never leaves a partial binary.
func writeExecutable(cacheDir, prefix, dest string, data []byte) (string, error) {
	if err := os.MkdirAll(cacheDir, 0o755); err != nil {
		return "", fmt.Errorf("create cache dir: %w", err)
	}
	tmp, err := os.CreateTemp(cacheDir, prefix+"-*")
	if err != nil {
		return "", fmt.Errorf("create temp file: %w", err)
	}
	name := tmp.Name()
	fail := func(err error) (string, error) {
		tmp.Close()
		os.Remove(name)
		return "", err
	}
	if _, err := tmp.Write(data); err != nil {
		return fail(fmt.Errorf("write %s: %w", prefix, err))
	}
	if err := tmp.Chmod(0o755); err != nil {
		return fail(fmt.Errorf("chmod %s: %w", prefix, err))
	}
	if err := tmp.Close(); err != nil {
		os.Remove(name)
		return "", fmt.Errorf("close %s: %w", prefix, err)
	}
	if err := os.Rename(name, dest); err != nil {
		os.Remove(name)
		return "", fmt.Errorf("install %s: %w", prefix, err)
	}
	return dest, nil
}
