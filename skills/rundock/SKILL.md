---
name: rundock
description: >-
  Use when starting, reusing, stopping, or checking local dev servers, folder
  servers, or multi-step test batteries in Rundock; rundock, rundock ensure,
  rundock status, rundock run, registry.json.
---

# Rundock CLI & State File

Inspect `%LOCALAPPDATA%\DevCentr\Rundock\registry.json` (Unix: `$XDG_STATE_HOME/rundock/registry.json`) or drive `rundock` via CLI instead of keeping `rundock mcp` loaded in local shell-capable harnesses.

## Commands

```powershell
# Inspect active/stopped cards (or read registry.json directly)
rundock status -json

# Reuse running/stopped card or start a docked server cleanly
rundock ensure --project <name> --branch <branch> --as <harness>:<chatId> -json -- pnpm dev --port {port}

# Restart or wake an existing card by id
rundock restart <id>
rundock wake <id>

# Run a transient silent verification battery
rundock run --name verify --transient --archive-on-exit --wait --step "Test::dub test --compiler=ldc2"
```

## Notes

- Reserve `rundock mcp` strictly for shell-less hosts that cannot inspect `registry.json` or execute `rundock` directly.
- Never pass an agent/harness name as `--name` when calling `ensure`.
