"""Credential check for the Hermes Vaultwarden secret source (ADR-053).

Run inside the hermes-agent container, as the hermes user (the image starts as
root and drops privileges with s6-setuidgid):

  kubectl exec -c hermes-agent <pod> -- env HOME=/opt/data \\
    /command/s6-setuidgid hermes /opt/hermes/.venv/bin/python /opt/hermes-check/check.py

For each of the four names it prints "<NAME>: set|unset / <source label>".
The source label is what get_secret_source() reports: "vaultwarden" when the
plugin applied the value, None for .env or shell values. Values are never
printed. Exit 0 when all four names are set, 1 otherwise, 2 when not run as a
non-root user.
"""

import os
import sys

NAMES = ("OPENROUTER_API_KEY", "TELEGRAM_BOT_TOKEN", "API_SERVER_KEY", "MCP_GATEWAY_KEY")


def main() -> int:
    if os.geteuid() == 0:
        print("FAIL: running as root; run through /command/s6-setuidgid hermes", file=sys.stderr)
        return 2

    # Plugin secret sources register only after discovery; load_hermes_dotenv()
    # does not trigger discovery itself (hermes_cli/plugins.py).
    from hermes_cli.plugins import discover_plugins
    from hermes_cli.env_loader import get_secret_source, load_hermes_dotenv

    discover_plugins()
    load_hermes_dotenv()

    missing = 0
    for name in NAMES:
        state = "set" if os.environ.get(name) else "unset"
        if state == "unset":
            missing += 1
        print(f"{name}: {state} / {get_secret_source(name)}")
    return 0 if missing == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
