#!/usr/bin/env bash
# Recreate the single-user Nix profile when ~/.local is a persistent volume.
#
# The image bakes Nix into /nix/store and sets:
#   ~/.nix-profile -> ~/.local/state/nix/profiles/profile
# A Dev Container mount on /home/node/.local (k8s-homelab-local) hides those
# profile generations, leaving a dangling ~/.nix-profile and no `nix` on PATH.
# Idempotent: no-op when nix.sh is already reachable.
set -euo pipefail

NIX_SH="${HOME}/.nix-profile/etc/profile.d/nix.sh"

if [ -e "$NIX_SH" ]; then
  exit 0
fi

echo "repair-nix-profile: ${HOME}/.nix-profile missing or dangling; repairing from /nix/store"

if [ ! -d /nix/store ]; then
  echo "repair-nix-profile: /nix/store missing (Nix not present in this image)" >&2
  exit 1
fi

env_path=""
# Newest user-environment that ships the nix CLI and profile snippet.
while IFS= read -r candidate; do
  [ -n "$candidate" ] || continue
  if [ -x "${candidate}/bin/nix" ] && [ -e "${candidate}/etc/profile.d/nix.sh" ]; then
    env_path="$candidate"
    break
  fi
done < <(find /nix/store -maxdepth 1 -type d -name '*-user-environment' -printf '%T@\t%p\n' 2>/dev/null | sort -rn | cut -f2-)

if [ -z "$env_path" ]; then
  echo "repair-nix-profile: no *-user-environment with bin/nix in /nix/store" >&2
  exit 1
fi

profiles_dir="${HOME}/.local/state/nix/profiles"
mkdir -p "$profiles_dir"

max=0
shopt -s nullglob
for link in "$profiles_dir"/profile-*-link; do
  n="${link##*/profile-}"
  n="${n%-link}"
  case "$n" in
    (*[!0-9]*) continue ;;
  esac
  if [ "$n" -gt "$max" ]; then
    max=$n
  fi
done
shopt -u nullglob

next=$((max + 1))
ln -sfn "$env_path" "$profiles_dir/profile-${next}-link"
ln -sfn "profile-${next}-link" "$profiles_dir/profile"

if [ ! -e "${HOME}/.nix-profile" ] && [ ! -L "${HOME}/.nix-profile" ]; then
  ln -sfn "$profiles_dir/profile" "${HOME}/.nix-profile"
fi

if [ ! -e "$NIX_SH" ]; then
  echo "repair-nix-profile: still missing $NIX_SH after linking $env_path" >&2
  exit 1
fi

echo "repair-nix-profile: linked $env_path -> $profiles_dir/profile"
