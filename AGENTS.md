# Rundock -- agent notes

- **Repo:** `dev-centr/rundock`. One repo, separate artifacts: the headless engine + CLI (`rundock`), the D client library (`rundock:client`), and the Tauri v2 + SolidJS desktop app (`desktop/`, built with `desktop/scripts/build-installer.ps1`, which bundles a release engine).
- **Scope:** session management and agentic glue only. Composing and launching test suites belongs to DevCentr Testbench, which will be a `rundock:client` consumer.
- **Engine owns everything.** Clients (CLI, desktop, DevCentr, tray) never own processes. Closing a client stops nothing. The session file (`registry.json`), retention settings (`settings.sdl`), and `events.jsonl` survive engine restarts. Rundock ships transient by default (`retainStopped = false`, `retainArchived = false`): stopped, exited, finished, and archived cards clear automatically (logs stay on disk) unless the user opts in via Settings or per-section **Enable history** buttons. When retention is enabled, managed cards that were running come back as `stopped` if the process is gone. An external card whose program is on the discovery exclude list is dropped.
- **Never auto-kill.** A card moves to the Unused section when every subscribed chat has disconnected. A card with no subscribers stays on the dock. Stop and destroy are user actions. `destroy` needs `--yes`; agents must not call it.
- **One server per worktree and framework.** `ensure` reuses a live server already running in that worktree when it is the same framework (so `pnpm dev` reuses a Vite process already there). A second listening port from that same server does not become another card. A different framework still gets its own card.
- **Subscribers are kept** with `connected` / `disconnected` status until the card is destroyed. `unsubscribe` marks disconnected; it does not remove.
- **Push hand-off:** offer to the most recently active connected subscriber first, then the next on decline, failure, or timeout.
- **Never switch a checkout.** `ensure --branch` reuses the worktree that has the branch or creates a linked worktree under `<org folder>/.worktrees/<repo>-<branch>`.
- **API contract:** `docs/api-v1.adoc`. Additive changes only within v1; clients ignore unknown fields.
- **Help:** `help.sdl` is the only help text (ProHelp). Help is checked only on Rundock's own arguments, never on the command after `--`.
- **Version:** the root `VERSION` file is the source of truth. The D side imports it at compile time. `scripts/stamp-version.ps1` copies it into the desktop package files that cannot read it (`desktop/package.json`, `desktop/src-tauri/Cargo.toml`, and the `rundock-desktop` entry in `Cargo.lock`). `tauri.conf.json` points at `../package.json`. A release tag must match `VERSION`.
- **Tests:** `dub test` (unit, fake launcher) and `tests/smoke.ps1` (end-to-end on Windows, private state dir / pipe / port).
- **Line endings:** UTF-8, no BOM, LF.
