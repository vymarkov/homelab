#!/bin/bash
set -e

echo "Running post-create setup for k8s-homelab devcontainer..."

if [ -d /home/node/.local ]; then
    echo "Updating ownership of /home/node/.local to node user..."
    sudo chown -R node:node /home/node/.local/
fi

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
