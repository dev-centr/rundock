# Rundock -- agent notes

- **Repo:** `dev-centr/rundock`. One repo, separate artifacts: the headless engine + CLI (`rundock`), the D client library (`rundock:client`), and the Tauri v2 + SolidJS desktop app (`desktop/`, built with `desktop/scripts/build-installer.ps1`, which bundles a release engine).
- **Scope:** session management and agentic glue only. Composing and launching test suites belongs to DevCentr Testbench, which will be a `rundock:client` consumer.
- **Engine owns everything.** Clients (CLI, desktop, DevCentr, tray) never own processes. Closing a client stops nothing. The session file (`registry.json`) and `events.jsonl` survive engine restarts; cards that were running come back as `stopped`.
- **Never auto-kill.** A card with no connected subscriber moves to the Unused section. Stop and destroy are user actions. `destroy` needs `--yes`; agents must not call it.
- **Subscribers are kept** with `connected` / `disconnected` status until the card is destroyed. `unsubscribe` marks disconnected; it does not remove.
- **Push hand-off:** offer to the most recently active connected subscriber first, then the next on decline, failure, or timeout.
- **Never switch a checkout.** `ensure --branch` reuses the worktree that has the branch or creates a linked worktree under `<org folder>/.worktrees/<repo>-<branch>`.
- **API contract:** `docs/api-v1.adoc`. Additive changes only within v1; clients ignore unknown fields.
- **Help:** `help.sdl` is the only help text (ProHelp). Help is checked only on Rundock's own arguments, never on the command after `--`.
- **Tests:** `dub test` (unit, fake launcher) and `tests/smoke.ps1` (end-to-end on Windows, private state dir / pipe / port).
- **Line endings:** UTF-8, no BOM, LF.
