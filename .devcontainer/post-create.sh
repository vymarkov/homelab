#!/bin/bash
set -e

echo "Running post-create setup for k8s-homelab devcontainer..."

DEVCONTAINER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ -d /home/node/.local ]; then
    echo "Updating ownership of /home/node/.local to node user..."
    sudo chown -R node:node /home/node/.local/
fi

# Persistent k8s-homelab-local volume on ~/.local can hide image-baked Nix
# profile links; restore them from /nix/store before any nix/devbox use.
bash "$DEVCONTAINER_DIR/repair-nix-profile.sh"

if [ ! -f .env ]; then
    echo "Creating .env from .env.example..."
    cp .env.example .env
    echo "Please update .env with your configuration (GH_TOKEN, etc.)"
fi

# https://github.com/direnv/direnv/issues/1418#issuecomment-2820125413
if [ ! -f ~/.config/direnv/direnv.toml ]; then
    echo "Creating ~/.config/direnv directory..."
    mkdir -p ~/.config/direnv
    touch ~/.config/direnv/direnv.toml
fi

if [ -f devbox.json ] && [ -n "$DEVBOX_ENABLED" ]; then
    echo "Installing devbox dependencies..."
    devbox install
else
    echo "DEVBOX_ENABLED is not set, skipping devbox installation."
fi

echo "Post-create setup complete!"
echo ""
echo "Next steps:"
echo "  1. Update .env file with your configuration (GH_TOKEN, etc.)"
echo "  2. For a local cluster: just k3d-up, then terraform -chdir=examples/complete init"
echo "  3. terraform/ is a module; see docs/k3d-dev-cluster.md"
echo ""
echo "For more information, see .devcontainer/README.md"
