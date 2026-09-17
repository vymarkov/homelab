#!/bin/bash
set -e

if [ -z "$CURSOR_API_KEY" ]; then
    echo "CURSOR_API_KEY is not set"
    echo "Please set CURSOR_API_KEY in the environment variables"
    echo "Skipping Cursor Agent startup"
    exit 0
fi

CURSOR_CLI_VERSION="$(agent --version 2>/dev/null || echo unknown)"

if [ -n "$CODESPACE_NAME" ]; then
    echo "Starting Cursor Agent for Codespace: $CODESPACE_NAME"
    agent worker start --worker-dir "$CODESPACE_VSCODE_FOLDER" --name="$CODESPACE_NAME" --label codespace="$CODESPACE_NAME" --label devcontainer=1 --label cursor_cli_version="$CURSOR_CLI_VERSION"
elif [ -n "$DEVPOD" ]; then
    if [ -n "$DEVCONTAINER_POST_ATTACH_COMMAND" ]; then
        echo "Detected DevPod environment with post-attach command. Skipping Cursor Agent startup since postAttachCommand does not work properly in DevPod environment"
        exit 0
    fi
    echo "Starting Cursor Agent for DevPod: $DEVPOD_NAME"
    agent worker start --name="$DEVPOD_WORKSPACE_ID" --label devpod="$DEVPOD_NAME" --label devcontainer=1 --label cursor_cli_version="$CURSOR_CLI_VERSION"
else
    echo "No DevPod or Codespace detected"
    echo "Starting Cursor Agent without metadata"
    agent worker start --label devcontainer=1
fi
