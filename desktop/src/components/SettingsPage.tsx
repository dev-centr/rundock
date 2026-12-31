import { For, Show, createSignal, onMount } from "solid-js";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Card as Panel, CardContent, CardHeader, CardTitle } from "~/components/ui/card";
import { Checkbox } from "~/components/ui/checkbox";
import { Separator } from "~/components/ui/separator";
import { Tooltip, TooltipContent, TooltipTrigger } from "~/components/ui/tooltip";
import {
  autostartStatus,
  openPath,
  quitApp,
  removeDiscoveryRule,
  revealPath,
  setAutostart,
  setWidgetPresence,
} from "../api";
import {
  autoHideWhenEmpty,
  cards,
  conn,
  discovery,
  engine,
  listenBinaries,
  listenServers,
  notifyCardGlow,
  notifyRaiseWindow,
  notifyToast,
  notifyWindowGlow,
  refreshDiscovery,
  retainArchived,
  retainStopped,
  retention,
  setAutoHideWhenEmpty,
  setListenBinaries,
  setListenServers,
  setNotifyCardGlow,
  setNotifyRaiseWindow,
  setNotifyToast,
  setNotifyWindowGlow,
  updateRetentionSettings,
} from "../store";
import { isDockLive } from "../api";
import { retentionModeLabel, retentionModeOf, retentionPatchForPreset } from "../lib/retention";
import GlassStyleControl from "./GlassStyleControl";
import KeyComboView from "./KeyCombo";
import { beginRecording, cancelRecording, recording, resetShortcuts, shortcutDefs, shortcutNotice, shortcuts } from "../lib/shortcuts";
import { UpdatesDiagnosticsBox } from "./UpdatesDiagnosticsBox";

/** App settings page opened from the footer Settings gear icon. */
export default function SettingsPage(props: {
  onOpenThemes?: () => void;
  onOpenEngineStatus?: () => void;
  onError: (m: string) => void;
}) {
  const [busy, setBusy] = createSignal(false);
  const [retentionBusy, setRetentionBusy] = createSignal(false);
  const [autostart, setAutostartSignal] = createSignal(true);

  const currentMode = () => retention().mode ?? retentionModeOf({ retainStopped: retainStopped(), retainArchived: retainArchived() });
  const stoppedCount = () => cards().filter((c) => !c.archived && !isDockLive(c)).length;
  const archivedCount = () => cards().filter((c) => !!c.archived).length;

  const applyRetention = async (patch: { retainStopped?: boolean; retainArchived?: boolean }) => {
    setRetentionBusy(true);
    try {
      await updateRetentionSettings(patch);
    } catch (e) {
      props.onError(String(e));
    } finally {
      setRetentionBusy(false);
    }
  };

  onMount(() => {
    void autostartStatus()
      .then((v) => setAutostartSignal(v))
      .catch(() => {});
  });

  const stateDir = () => engine()?.info?.stateDir || "";

  const toggleAutostart = async (enabled: boolean) => {
    try {
      const next = await setAutostart(enabled);
      setAutostartSignal(next);
    } catch (e) {
      props.onError(String(e));
    }
  };

  const removeRule = async (path: string) => {
    setBusy(true);
    try {
      await removeDiscoveryRule(path);
      await refreshDiscovery();
    } catch (e) {
      props.onError(String(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <section class="mx-auto flex max-w-6xl flex-col gap-4">
      <header class="flex flex-wrap items-start justify-between gap-4 rounded-xl border border-border-subtle/80 bg-surface-1/75 px-6 py-5 shadow-tile">
        <div class="min-w-0 space-y-1">
          <h1 class="font-display text-2xl font-semibold tracking-tight">Settings</h1>
          <p class="max-w-2xl text-sm text-muted-foreground">
            Appearance, desktop widget behavior, shortcuts, discovery rules, and updates.
          </p>
        </div>
        <Show when={props.onOpenThemes || props.onOpenEngineStatus}>
          <div class="flex shrink-0 flex-wrap items-center gap-2">
            <Show when={props.onOpenThemes}>
              <Button size="sm" variant="outline" onClick={() => props.onOpenThemes?.()}>
                Themes
              </Button>
            </Show>
            <Show when={props.onOpenEngineStatus}>
              <Button size="sm" variant="outline" onClick={() => props.onOpenEngineStatus?.()}>
                Engine status
              </Button>
            </Show>
          </div>
        </Show>
      </header>

      <div class="grid grid-cols-1 gap-4 lg:grid-cols-2">
        <Panel>
          <CardHeader class="pb-3">
            <CardTitle class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Desktop widget</CardTitle>
          </CardHeader>
          <CardContent class="flex flex-col gap-3">
            <p class="text-sm text-muted-foreground">
              Rundock starts when you sign in to Windows and stays up without a system tray icon. Closing the window hides it. By default, new or detected services show a clickable toast and pulse-glow the card without stealing focus. Notices expire after 5 hours. All notices pause while another app is fullscreen.
            </p>
            <div class="flex flex-col gap-2.5">
              <GlassStyleControl />
              <Separator class="my-1" />
              <Checkbox
                checked={autostart()}
                onChange={(v) => void toggleAutostart(v)}
                label="Start when I sign in to Windows"
              />
              <Checkbox
                checked={autoHideWhenEmpty()}
                onChange={setAutoHideWhenEmpty}
                label="Hide from taskbar when no services are running"
              />
              <Separator class="my-1" />
              <div class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Launch & detection notifications</div>
              <Checkbox
                checked={notifyToast()}
                onChange={setNotifyToast}
                label="Show clickable toast notification (opens Rundock and scrolls to the card)"
              />
              <Checkbox
                checked={notifyCardGlow()}
                onChange={setNotifyCardGlow}
                label="Pulse-glow the launched/detected card until hovered while focused, or for 5 hours at most"
              />
              <Checkbox
                checked={notifyRaiseWindow()}
                onChange={setNotifyRaiseWindow}
                label="Raise main window above other apps without stealing focus"
              />
              <Checkbox
                checked={notifyWindowGlow()}
                onChange={setNotifyWindowGlow}
                label="Glow main window border on notice"
              />
            </div>
            <Separator />
            <div class="flex flex-wrap items-center gap-2">
              <Button
                size="sm"
                variant="outline"
                onClick={() => void setWidgetPresence(false, true, false).catch((e) => props.onError(String(e)))}
              >
                Hide to background
              </Button>
              <Tooltip>
                <TooltipTrigger
                  as={Button}
                  size="sm"
                  variant="destructive"
                  onClick={() => void quitApp().catch((e) => props.onError(String(e)))}
                >
                  Quit Rundock
                </TooltipTrigger>
                <TooltipContent>Exit the persistent desktop app; detached services keep running in the engine</TooltipContent>
              </Tooltip>
            </div>
          </CardContent>
        </Panel>

        <Panel>
          <CardHeader class="flex-row items-center justify-between gap-2 space-y-0 pb-3">
            <CardTitle class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">
              Process discovery rules
            </CardTitle>
            <Show when={discovery()?.userRulesPath}>
              <Button
                size="xs"
                variant="link"
                onClick={() =>
                  void openPath(discovery()!.userRulesPath).catch(() =>
                    revealPath(stateDir()).catch((e) => props.onError(String(e))),
                  )
                }
              >
                Open discovery-rules.sdl
              </Button>
            </Show>
          </CardHeader>
          <CardContent class="flex flex-col gap-3">
            <div class="flex flex-col gap-1.5 rounded-md border border-border-subtle bg-surface-0 px-3 py-2.5">
              <div class="flex flex-wrap items-center justify-between gap-3">
                <span class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Listen for</span>
                <div class="flex flex-wrap items-center gap-4">
                  <Checkbox
                    checked={listenServers()}
                    disabled={conn() !== "connected"}
                    onChange={(v) => void setListenServers(v).catch((e) => props.onError(String(e)))}
                    label="Servers"
                  />
                  <Checkbox
                    checked={listenBinaries()}
                    disabled={conn() !== "connected"}
                    onChange={(v) => void setListenBinaries(v).catch((e) => props.onError(String(e)))}
                    label="Binary runs"
                  />
                </div>
              </div>
              <p class="text-xs text-muted-foreground">
                Servers watches local TCP ports; Binary runs detects executables launched from your included folders (never prompts for unknown paths).
              </p>
            </div>
            <p class="text-sm text-muted-foreground">
              Declarative rules in <code class="font-mono text-xs">profiles/process-discovery.sdl</code> and{" "}
              <code class="font-mono text-xs">discovery-rules.sdl</code> decide which local listening services are auto-detected (longest path prefix wins).
              <Show when={discovery()}>
                {" "}
                Polling every {discovery()!.pollIntervalSec}s · boot grace {discovery()!.bootGraceSec}s ·{" "}
                {discovery()!.rules.length} active rule{discovery()!.rules.length === 1 ? "" : "s"}.
              </Show>
            </p>
            <Show
              when={(discovery()?.userRules?.length ?? 0) > 0}
              fallback={
                <p class="rounded-md border border-dashed border-border-subtle px-3 py-2.5 text-xs text-muted-foreground">
                  No custom folder Include/Exclude rules saved yet. When Rundock spots a local server in a new folder, it will ask you which folder depth to include or exclude.
                </p>
              }
            >
              <div class="flex flex-col gap-1.5">
                <For each={discovery()!.userRules}>
                  {(r) => (
                    <div class="flex items-center justify-between gap-2 rounded-md border border-border-subtle bg-surface-0 px-2.5 py-1.5 text-xs">
                      <div class="flex min-w-0 items-center gap-2">
                        <Badge
                          round
                          variant={r.action === "include" ? "running" : "error"}
                          class="shrink-0 capitalize"
                        >
                          {r.action}
                        </Badge>
                        <Tooltip>
                          <TooltipTrigger as="span" class="truncate font-mono">
                            {r.path}
                          </TooltipTrigger>
                          <TooltipContent class="max-w-md break-all font-mono">{r.expandedPath || r.path}</TooltipContent>
                        </Tooltip>
                      </div>
                      <Button
                        size="xs"
                        variant="quiet"
                        disabled={busy()}
                        onClick={() => void removeRule(r.path)}
                      >
                        Remove
                      </Button>
                    </div>
                  )}
                </For>
              </div>
            </Show>
          </CardContent>
        </Panel>
      </div>

      <Panel data-testid="retention-settings-panel">
        <CardHeader class="flex-row items-center justify-between gap-2 space-y-0 pb-3">
          <div class="flex flex-wrap items-center gap-2">
            <CardTitle class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">
              History & retention
            </CardTitle>
            <Badge round variant={currentMode() === "transient" ? "subtle" : "outline"} data-testid="retention-mode-badge">
              {retentionModeLabel(currentMode())}
            </Badge>
          </div>
          <Show when={retention().settingsPath}>
            <Button
              size="xs"
              variant="link"
              onClick={() =>
                void openPath(retention().settingsPath!).catch(() =>
                  revealPath(stateDir()).catch((e) => props.onError(String(e))),
                )
              }
            >
              Open settings.sdl
            </Button>
          </Show>
        </CardHeader>
        <CardContent class="flex flex-col gap-3">
          <p class="text-sm text-muted-foreground">
            Rundock starts transient by default so stopped servers and one-off runs don't pile up across worktrees. Log files always stay on disk.
          </p>
          <div class="flex flex-wrap items-center gap-2">
            <span class="mr-1 text-xs font-semibold uppercase tracking-wider text-muted-foreground">Retention level</span>
            <Button
              size="xs"
              variant={!retainStopped() && !retainArchived() ? "default" : "outline"}
              data-testid="retention-preset-transient"
              disabled={conn() !== "connected" || retentionBusy()}
              onClick={() => void applyRetention(retentionPatchForPreset("transient"))}
            >
              Transient (no history)
            </Button>
            <Button
              size="xs"
              variant={retainStopped() && !retainArchived() ? "default" : "outline"}
              data-testid="retention-preset-stopped"
              disabled={conn() !== "connected" || retentionBusy()}
              onClick={() => void applyRetention(retentionPatchForPreset("stopped"))}
            >
              Stopped only
            </Button>
            <Button
              size="xs"
              variant={retainStopped() && retainArchived() ? "default" : "outline"}
              data-testid="retention-preset-full"
              disabled={conn() !== "connected" || retentionBusy()}
              onClick={() => void applyRetention(retentionPatchForPreset("full"))}
            >
              Stopped & archived
            </Button>
          </div>
          <Separator />
          <div class="flex flex-col gap-3">
            <div class="flex flex-col gap-1">
              <Checkbox
                data-testid="setting-retain-stopped"
                checked={retainStopped()}
                disabled={conn() !== "connected" || retentionBusy()}
                onChange={(v) => void applyRetention({ retainStopped: v })}
                label="Keep stopped & finished runs"
              />
              <p class="pl-6 text-xs text-muted-foreground">
                Keeps stopped, exited, and finished cards in the Stopped section so you can restart or re-run them. Turning this off clears existing stopped cards from Rundock.
              </p>
            </div>
            <div class="flex flex-col gap-1">
              <Checkbox
                data-testid="setting-retain-archived"
                checked={retainArchived()}
                disabled={conn() !== "connected" || retentionBusy()}
                onChange={(v) => void applyRetention({ retainArchived: v })}
                label="Keep archived runs"
              />
              <p class="pl-6 text-xs text-muted-foreground">
                Enables the Archived section, manual archiving, and --archive-on-exit retention. Turning this off clears existing archived cards from Rundock.
              </p>
            </div>
          </div>
          <p class="text-xs text-muted-foreground">
            Currently holding {stoppedCount()} stopped · {archivedCount()} archived card{archivedCount() === 1 ? "" : "s"}.
          </p>
        </CardContent>
      </Panel>

      <Panel>
        <CardHeader class="pb-3">
          <CardTitle class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Keyboard</CardTitle>
        </CardHeader>
        <CardContent class="flex flex-col gap-3">
          <p class="text-sm text-muted-foreground">
            Back and forward are keyboard only. They move up and down the page, not through a visit history. Click Change, then press the new combination. Esc cancels.
          </p>
          <div class="flex flex-col gap-2">
            <For each={shortcutDefs}>
              {(def) => (
                <div class="flex flex-wrap items-center justify-between gap-3 rounded-md border border-border-subtle bg-surface-0 px-3 py-2">
                  <div class="min-w-0">
                    <div class="text-sm font-medium text-foreground">{def.label}</div>
                    <div class="text-xs text-muted-foreground">{def.detail}</div>
                  </div>
                  <div class="flex items-center gap-2">
                    <KeyComboView combo={shortcuts()[def.id]} />
                    <Button
                      size="sm"
                      variant={recording() === def.id ? "default" : "outline"}
                      aria-pressed={recording() === def.id}
                      onClick={() => (recording() === def.id ? cancelRecording() : beginRecording(def.id))}
                    >
                      {recording() === def.id ? "Press keys…" : "Change"}
                    </Button>
                  </div>
                </div>
              )}
            </For>
          </div>
          <Show when={shortcutNotice()}>
            <p role="status" class="text-sm text-status-error">
              {shortcutNotice()}
            </p>
          </Show>
          <Button size="sm" variant="quiet" class="self-start px-2" onClick={resetShortcuts}>
            Reset to defaults
          </Button>
        </CardContent>
      </Panel>

      <UpdatesDiagnosticsBox />
    </section>
  );
}
