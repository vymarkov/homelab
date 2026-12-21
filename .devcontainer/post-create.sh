#!/bin/bash
set -e

echo "Running post-create setup for k8s-homelab devcontainer..."

# Dev Container features install as root with HOME=/home/node, so they leave
# root-owned files in the user's cache, state and npm dirs. Tools then fail with
# EACCES (opencode: mkdir ~/.cache/opencode; mise npm: backends).
for dir in /home/node/.local /home/node/.cache /home/node/.npm; do
    if [ -d "$dir" ]; then
        echo "Updating ownership of $dir to node user..."
        sudo chown -R node:node "$dir"
    fi
done

if [ ! -f .env ]; then
    echo "Creating .env from .env.example..."
    cp .env.example .env
    echo "Please update .env with your configuration (GH_TOKEN, etc.)"
fi

echo "Installing the mise toolchain..."
mise trust --yes mise.toml
mise install --locked

echo "Post-create setup complete!"
echo ""
echo "Next steps:"
echo "  1. Update .env file with your configuration (GH_TOKEN, etc.)"
echo "  2. For a local cluster: mise exec -- just k3d-up, then terraform -chdir=examples/complete init"
echo "  3. terraform/ is a module; see docs/k3d-dev-cluster.md"
echo ""
echo "For more information, see .devcontainer/README.md"
