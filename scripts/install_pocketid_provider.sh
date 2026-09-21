#!/usr/bin/env bash
# Install irashack/pocketid (unpublished) into a Terraform filesystem mirror.
# See: https://github.com/irashack/terraform-provider-pocketid/blob/v2.4.1/INSTALL.md
#
# Usage:
#   ./scripts/install_pocketid_provider.sh
#   PLATFORM=darwin_arm64 ./scripts/install_pocketid_provider.sh
#   ./scripts/install_pocketid_provider.sh linux_amd64 linux_arm64
#
# Then:
#   eval "$(./scripts/install_pocketid_provider.sh --print-env)"
#   # or: export TF_CLI_CONFIG_FILE=...  (printed on stdout at end)

set -euo pipefail

VERSION="${POCKETID_PROVIDER_VERSION:-2.4.1}"
# SHA256 of terraform-provider-pocketid_${VERSION}_SHA256SUMS from v2.4.1 release notes
EXPECTED_MANIFEST_SHA256="${POCKETID_PROVIDER_SUMS_SHA256:-7a81bf9fb7f7dfb8a7a848caadfd181dd93519d21b21b17896e9c3e0aa81d072}"
MIRROR="${POCKETID_PROVIDER_MIRROR:-${HOME}/.local/share/pocketid-provider-mirror}"
TFRC="${POCKETID_PROVIDER_TFRC:-${HOME}/.config/terraform/pocketid-irashack.tfrc}"
PROVIDER_ADDR="registry.terraform.io/irashack/pocketid"
RELEASE_BASE="https://github.com/irashack/terraform-provider-pocketid/releases/download/v${VERSION}"

print_env_only=false
platforms=()

for arg in "$@"; do
  case "$arg" in
    --print-env)
      print_env_only=true
      ;;
    -h|--help)
      sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      platforms+=("$arg")
      ;;
  esac
done

detect_platform() {
  local os arch
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  arch="$(uname -m)"
  case "$arch" in
    x86_64|amd64) arch="amd64" ;;
    aarch64|arm64) arch="arm64" ;;
    *)
      echo "error: unsupported arch $arch; pass platform explicitly (e.g. linux_amd64)" >&2
      exit 1
      ;;
  esac
  case "$os" in
    linux|darwin) echo "${os}_${arch}" ;;
    *)
      echo "error: unsupported OS $os; pass platform explicitly" >&2
      exit 1
      ;;
  esac
}

if [[ ${#platforms[@]} -eq 0 ]]; then
  if [[ -n "${PLATFORM:-}" ]]; then
    platforms=("$PLATFORM")
  else
    platforms=("$(detect_platform)")
  fi
fi

sha256_file() {
  local file="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$file" | awk '{print $1}'
  else
    shasum -a 256 "$file" | awk '{print $1}'
  fi
}

# Verify archive basename listed in sums file; must run with cwd = directory containing the archive.
verify_archive_in_dir() {
  local sums_path="$1"
  local archive="$2"
  local line
  line="$(awk -v file="$archive" '$2 == file { print }' "$sums_path")"
  if [[ -z "$line" ]]; then
    echo "error: $archive not listed in $(basename "$sums_path")" >&2
    exit 1
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    echo "$line" | sha256sum -c -
  else
    echo "$line" | shasum -a 256 -c -
  fi
}

if [[ "$print_env_only" == true ]]; then
  if [[ ! -f "$TFRC" ]]; then
    echo "error: $TFRC missing; run $0 without --print-env first" >&2
    exit 1
  fi
  printf 'export TF_CLI_CONFIG_FILE=%q\n' "$TFRC"
  exit 0
fi

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

sums="terraform-provider-pocketid_${VERSION}_SHA256SUMS"
curl --fail --location --silent --show-error \
  --output "${tmpdir}/${sums}" \
  "${RELEASE_BASE}/${sums}"

actual_sums_sha="$(sha256_file "${tmpdir}/${sums}")"
if [[ "$actual_sums_sha" != "$EXPECTED_MANIFEST_SHA256" ]]; then
  echo "error: SHA256SUMS digest mismatch" >&2
  echo "  expected: $EXPECTED_MANIFEST_SHA256" >&2
  echo "  actual:   $actual_sums_sha" >&2
  exit 1
fi

mirror_provider_dir="${MIRROR}/${PROVIDER_ADDR}"
mkdir -p "$mirror_provider_dir"

for platform in "${platforms[@]}"; do
  archive="terraform-provider-pocketid_${VERSION}_${platform}.zip"
  dest="${mirror_provider_dir}/${archive}"
  if [[ -f "$dest" ]]; then
    (
      cd "$mirror_provider_dir"
      verify_archive_in_dir "${tmpdir}/${sums}" "$archive"
    )
    echo "ok: $archive already in mirror"
    continue
  fi

  curl --fail --location --silent --show-error \
    --output "${tmpdir}/${archive}" \
    "${RELEASE_BASE}/${archive}"
  (
    cd "$tmpdir"
    verify_archive_in_dir "${tmpdir}/${sums}" "$archive"
  )
  cp "${tmpdir}/${archive}" "$dest"
  echo "installed: $dest"
done

mkdir -p "$(dirname "$TFRC")"
abs_mirror="$(cd "$MIRROR" && pwd)"
cat >"$TFRC" <<EOF
provider_installation {
  filesystem_mirror {
    path    = "${abs_mirror}"
    include = ["${PROVIDER_ADDR}"]
  }
  direct {
    exclude = ["${PROVIDER_ADDR}"]
  }
}
EOF

echo "wrote: $TFRC"
echo "export TF_CLI_CONFIG_FILE=${TFRC}"
