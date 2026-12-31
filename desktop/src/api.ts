// Thin wrappers over the Rust commands. The Rust side talks to the engine's
// loopback HTTP API (http://127.0.0.1:17360/v1/) with the X-Rundock-Client
// header, so the webview never needs CORS or an allow-listed Origin.
import { invoke } from "@tauri-apps/api/core";
import type { RetentionSettings } from "./lib/retention";
export type { RetentionMode, RetentionSettings } from "./lib/retention";

export type Kind = "server" | "folder-server" | "gui" | "cli-run";

export interface Subscriber {
  harness: string;
  chatId: string;
  purpose: string;
  status: "connected" | "disconnected" | string;
  since: string;
  lastActiveAt: string;
}

export interface Worktree {
  path: string;
  label: string;
  branch: string;
  head: string;
  dirtyHash: string;
  repoCommonDir: string;
  linked: boolean;
}

export interface Initiator {
  harness: string;
  chatId: string;
  terminal: string;
  via: string;
  at: string;
  parentPid?: number;
  starterExePath?: string;
  starterName?: string;
  starterHarness?: string;
  starterChatId?: string;
}

/** Notices expire after five hours even if Action Center or a hovered toast would keep them. */
export const NOTICE_MAX_AGE_MS = 5 * 60 * 60 * 1000;

export interface ToastPayload {
  id: string;
  title: string;
  body: string;
  cardKey: string;
  kind?: string;
  project?: string;
  port?: number;
  badge?: string;
  issuedAtUnix?: number;
}

export interface PushInfo {
  state: string;
  offeredTo: string;
  offeredAt: string;
  holder: string;
  queue: string[];
  tried: string[];
  requestedAt: string;
  reason: string;
}

export interface BatteryStep {
  index: number;
  label: string;
  command: string[];
  cwd: string;
  env?: Record<string, string>;
  continueOnError: boolean;
  status: "pending" | "running" | "succeeded" | "failed" | "skipped" | "stopped" | string;
  exitCode: number;
  startedAt: string;
  endedAt: string;
  elapsedSec: number;
  logOffset: number;
  logEndOffset: number;
  pid: number;
}

export interface StepSummary {
  total: number;
  completed: number;
  passed: number;
  failed: number;
  skipped: number;
  running: number;
  pending: number;
  stopped: number;
}

export interface Card {
  id: string;
  num: number;
  key: string;
  project: string;
  variant: string;
  name: string;
  kind: Kind | string;
  groupId: string;
  worktree: Worktree;
  icon: string;
  url: string;
  port: number;
  portAuto: boolean;
  command: string[];
  cwd: string;
  env?: Record<string, string>;
  steps?: BatteryStep[];
  isBattery?: boolean;
  continueOnError?: boolean;
  currentStep?: number;
  stepSummary?: StepSummary;
  transient?: boolean;
  archiveOnExit?: boolean;
  archived?: boolean;
  archivedAt?: string;
  observed?: boolean;
  exePath?: string;
  externalLogMode?: string;
  externalLogPath?: string;
  externalLogDetail?: string;
  externalLogAttached?: boolean;
  initiator: Initiator;
  subscribers: Subscriber[];
  connectedSubscribers: number;
  section: "active" | "stopped" | "archived" | string;
  status: string;
  startedAt: string;
  endedAt: string;
  elapsedSec: number;
  exitCode: number;
  pid: number;
  logPath: string;
  /** Why the last state change happened, including a port diagnosis for a process Rundock did not start. */
  lastReason?: string;
  push: PushInfo;
  pushState: string;
  stale: boolean;
  runCount: number;
  serveDir?: string;
}

export interface EngineInfo {
  name: string;
  version: string;
  apiVersion: number;
  pid: number;
  pipe: string;
  httpPort: number;
  stateDir: string;
  exePath?: string;
  startedAt: string;
  liveCards: number;
  seq: number;
}

export interface EngineStatus {
  running: boolean;
  started: boolean;
  path: string | null;
  info: EngineInfo | null;
  error: string | null;
}

export interface ContextItem {
  id: string;
  kind: "dotenv" | "venv" | "container" | "runtime-pin" | "dev-shell" | "platform-env" | "action" | "run-env" | "settings" | string;
  label: string;
  title: string;
  detail?: string;
  path?: string;
  relPath?: string;
  scope: "target" | "launch" | "worktree" | "env" | "action" | string;
  profileId?: string;
  schemaId?: string;
  format?: string;
  source?: string;
  reason?: string;
  actionId?: string;
  isDirectory: boolean;
  activeForRun: boolean;
  uniConfigCompatible: boolean;
}

export interface CardContext {
  id: string;
  key: string;
  launchDir: string;
  targetDir: string;
  worktreeDir: string;
  envMode: string;
  detectedStacks: string[];
  activeStacks: string[];
  activeCommands: string[];
  environment: ContextItem[];
  settings: ContextItem[];
}

export interface ToolStatus {
  installed: boolean;
  path: string | null;
}

export interface DockerContainer {
  id: string;
  names: string;
  image: string;
  state: string;
  status: string;
  ports: string;
  composeProject: string;
  workingDir: string;
  matchesCard: boolean;
}

export interface DockerBrowseResult {
  installed: boolean;
  running: boolean;
  desktopInstalled: boolean;
  error: string | null;
  containers: DockerContainer[];
}

export interface DevCentrStatus {
  installed: boolean;
  path: string | null;
  protocol: boolean;
}

export interface InstallResult {
  method: string;
  started: boolean;
  command: string | null;
  message: string;
  url: string;
}

export interface McpSetupInfo {
  command: string;
  args: string[];
  onPath: boolean;
  pathBinary: string | null;
  resolvedBinary: string | null;
}

export interface McpTestResult {
  ok: boolean;
  command: string;
  serverName: string | null;
  serverVersion: string | null;
  protocolVersion: string | null;
  toolCount: number;
  resourceCount: number;
  tools: string[];
  resources: string[];
  error: string | null;
}

export const DEVCENTR_SITE = "https://devcentr.org";
export const DEVCENTR_DOWNLOAD = "https://devcentr.org/download";

export function api<T = any>(method: "GET" | "POST", path: string, body?: unknown): Promise<T> {
  return invoke<T>("api", { method, path, body: body ?? null });
}

export const ref = (c: Card) => encodeURIComponent(c.key);

export interface DiscoveryRuleEntry {
  action: "include" | "exclude" | string;
  path: string;
  expandedPath: string;
  source: string;
}

export interface PendingDiscovery {
  id: string;
  pid: number;
  port: number;
  url: string;
  exePath: string;
  exeName: string;
  cwd: string;
  command: string[];
  commandLine: string;
  pathSegments: string[];
  detectedAt: string;
}

export interface DiscoveryState {
  pending: PendingDiscovery[];
  rules: DiscoveryRuleEntry[];
  userRules: DiscoveryRuleEntry[];
  userRulesPath: string;
  pollIntervalSec: number;
  bootGraceSec: number;
  listenServers?: boolean;
  listenBinaries?: boolean;
  initialScanDone?: boolean;
  lastScannedAt?: string;
}

export interface PresenceResult {
  visible: boolean;
  skipTaskbar: boolean;
  deferredFullscreen: boolean;
}

export const getState = (includeArchived = true) =>
  api<{ seq: number; cards: Card[]; archivedCount?: number; pendingDiscoveryCount?: number; retention?: RetentionSettings }>(
    "GET",
    includeArchived ? "/v1/state?includeArchived=true" : "/v1/state",
  );
export const getSettings = () => api<RetentionSettings>("GET", "/v1/settings");
export const updateSettings = (patch: {
  retainStopped?: boolean;
  retainArchived?: boolean;
  autoCheckUpdates?: boolean;
}) => api<RetentionSettings>("POST", "/v1/settings", patch);
export const getEngineInfo = () => api<EngineInfo>("GET", "/v1/engine");
export const getDiscovery = () => api<DiscoveryState>("GET", "/v1/discovery");
export const decideDiscovery = (id: string, action: "include" | "exclude" | "dismiss", pathPrefix = "") =>
  api<DiscoveryState>("POST", "/v1/discovery/decide", { id, action, pathPrefix });
export const removeDiscoveryRule = (path: string) =>
  api<DiscoveryState>("POST", "/v1/discovery/rules/remove", { path });
export const updateDiscoverySettings = (patch: { listenServers?: boolean; listenBinaries?: boolean }) =>
  api<DiscoveryState>("POST", "/v1/discovery/settings", patch);
export const getCardContext = (c: Card) => api<CardContext>("GET", `/v1/cards/${ref(c)}/context`);
/** A role span from shell-colorizer; `start16` / `end16` are UTF-16 offsets into `text`. */
export interface OutputSpan {
  start: number;
  end: number;
  start16: number;
  end16: number;
  role: string;
  rgbLight: string;
  rgbDark: string;
}
/** One visible output line: escapes removed, carriage-return overwrites applied. */
export interface OutputLine {
  text: string;
  spans: OutputSpan[];
}
export interface CardOutput {
  id: string;
  logPath: string;
  step?: number;
  lines: string[];
  text: string;
  /** Set when the log is empty because Rundock did not start the process. */
  notice?: string;
  /** Present on engines with shell-colorizer; older engines send only `lines`. */
  colorized?: OutputLine[];
}
export const getOutput = (c: Card, tail = 400, step?: number) =>
  api<CardOutput>("GET", `/v1/cards/${ref(c)}/output?tail=${tail}${step !== undefined ? `&step=${step}` : ""}`);

/** Colorized lines when the engine sends them, else the plain lines with no spans. */
export const outputLines = (o: CardOutput): OutputLine[] =>
  Array.isArray(o.colorized) ? o.colorized : (o.lines ?? []).map((text) => ({ text, spans: [] }));
export const cardAction = (
  c: Card,
  action: "stop" | "kill" | "wake" | "freeze" | "rerun" | "push" | "archive" | "unarchive" | "takeover" | "attach-log" | "detach-log",
) => api<Card>("POST", `/v1/cards/${ref(c)}/${action}`, {});
export const destroyCard = (c: Card) => api("POST", `/v1/cards/${ref(c)}/destroy`, { confirm: true });
export const ensureCard = (params: Record<string, unknown>) =>
  api<{ action: string; card: Card }>("POST", "/v1/cards/ensure", params);

export const ensureEngine = () => invoke<EngineStatus>("ensure_engine");
export const startedInBackground = () => invoke<boolean>("started_in_background");
export const isFullscreenActive = () => invoke<boolean>("is_fullscreen_active");
export const setWidgetPresence = (visible: boolean, skipTaskbar: boolean, activate = false) =>
  invoke<PresenceResult>("set_widget_presence", { visible, skipTaskbar, activate });
export const surfaceNotice = () => invoke<PresenceResult>("surface_notice");
export const getPendingToast = () => invoke<ToastPayload | null>("get_pending_toast");
export const showToastNotice = (payload: ToastPayload) => invoke<boolean>("show_toast_notice", { payload });
export const dismissToastNotice = () => invoke<void>("dismiss_toast_notice");
export const activateToastTarget = (cardKey: string) => invoke<void>("activate_toast_target", { cardKey });
export const extractExeIcon = (exePath: string) => invoke<string | null>("extract_exe_icon", { exePath });
export const sendAgentBusPrompt = (harness: string, chatId: string, prompt: string, cwd?: string) =>
  invoke<string>("send_agent_bus_prompt", { harness, chatId, prompt, cwd: cwd ?? null });
export const openHarnessChat = (harness: string, chatId: string) =>
  invoke<void>("open_harness_chat", { harness, chatId });
export const notifyService = (title: string, body: string) =>
  invoke<boolean>("notify_service", { title, body });
export const autostartStatus = () => invoke<boolean>("autostart_status");
export const setAutostart = (enabled: boolean) => invoke<boolean>("set_autostart", { enabled });
export const quitApp = () => invoke<void>("quit_app");

export interface UpdateStatus {
  policy: string;
  updatePolicy?: string;
  installChannel: string;
  currentVersion: string;
  latestVersion?: string | null;
  notesUrl?: string | null;
  releaseNotesUrl?: string | null;
  mandatory: boolean;
  updateAvailable: boolean;
  canApply: boolean;
  updateStatus?: string;
  message: string;
  statusMessage?: string;
  feedUrl: string;
  lastCheckedAt?: string | null;
  autoCheckEnabled?: boolean;
  managedCommand?: string | null;
  storeManaged?: boolean;
  storefrontName?: string | null;
  lastKnownGoodRepoUrl?: string | null;
  watchFeedUrl?: string | null;
  packageManagerFeedUrl?: string | null;
  wingetPublishedVersion?: string | null;
  watchStatus?: string;
  probeLogSummary?: string[];
  cascadeTrace?: string[];
}
export const clientIdentity = () => invoke<{ pid: number; exePath: string }>("client_identity");
export const getUpdateStatus = () => api<UpdateStatus>("GET", "/v1/updates");
export const checkForUpdate = () => api<UpdateStatus>("POST", "/v1/updates/check", {});
export const applyUpdate = async (): Promise<UpdateStatus> => {
  const id = await clientIdentity().catch(() => ({ pid: 0, exePath: "" }));
  const res = await api<UpdateStatus>("POST", "/v1/updates/apply", {
    callerPid: id.pid,
    callerExe: id.exePath,
  });
  await quitApp();
  return res;
};
export const mcpSetupInfo = () => invoke<McpSetupInfo>("mcp_setup_info");
export const testMcpServer = () => invoke<McpTestResult>("test_mcp_server");
export const openUrl = (url: string) => invoke<void>("open_url", { url });

/** Native save dialog. Returns the path written, or null when the dialog is cancelled. */
export const saveThemeFile = (suggestedName: string, contents: string) =>
  invoke<string | null>("save_theme_file", { suggestedName, contents });

/** Native open dialog. Returns the file text, or null when the dialog is cancelled. */
export const openThemeFile = () => invoke<string | null>("open_theme_file");

/** Post a theme to the Rundock GitHub discussions. Returns the discussion URL. */
export const publishThemeDiscussion = (title: string, body: string) =>
  invoke<string>("publish_theme_discussion", { title, body });
export const openPath = (path: string) => invoke<void>("open_path", { path });
export const revealPath = (path: string) => invoke<void>("reveal_path", { path });
export const setZoom = (scale: number) => invoke<void>("set_zoom", { scale });
export const loadIcon = (icon: string, cwd: string, worktree: string, url: string, live: boolean) =>
  invoke<string | null>("load_icon", { icon, cwd, worktree, url, live });
export const devcentrStatus = () => invoke<DevCentrStatus>("devcentr_status");
export const openInDevCentr = (path: string) => invoke<void>("open_in_devcentr", { path });
export const installDevCentr = () => invoke<InstallResult>("install_devcentr");
export const uniconfigStatus = () => invoke<ToolStatus>("uniconfig_status");
export const openInUniConfig = (path: string) => invoke<void>("open_in_uniconfig", { path });
export const dockerBrowse = (cwd: string, worktree: string) =>
  invoke<DockerBrowseResult>("docker_browse", { cwd, worktree });
export const openDockerDesktop = () => invoke<void>("open_docker_desktop");

/** Split a command line into argv. Handles "double" and 'single' quotes. */
export function splitCommand(line: string): string[] {
  const out: string[] = [];
  let cur = "";
  let quote: string | null = null;
  let has = false;
  for (const ch of line.trim()) {
    if (quote) {
      if (ch === quote) quote = null;
      else cur += ch;
    } else if (ch === '"' || ch === "'") {
      quote = ch;
      has = true;
    } else if (/\s/.test(ch)) {
      if (has || cur.length) out.push(cur);
      cur = "";
      has = false;
    } else {
      cur += ch;
    }
  }
  if (has || cur.length) out.push(cur);
  return out;
}

export function joinCommand(argv: string[]): string {
  return argv.map((a) => (/[\s"]/.test(a) || a === "" ? `"${a.replace(/"/g, '\\"')}"` : a)).join(" ");
}

export const isLive = (c: Card) => c.status === "running" || c.status === "starting";
export const isDockLive = (c: Card) => c.status === "running" || c.status === "starting" || c.status === "frozen";
export const isRun = (c: Card) => c.kind === "cli-run";
export const isBattery = (c: Card) => !!(c.isBattery || (c.steps && c.steps.length > 0));

const FRAMEWORKS = [
  "solid-start",
  "solidstart",
  "vinxi",
  "vite",
  "next",
  "nuxt",
  "nuxi",
  "astro",
  "svelte-kit",
  "remix",
  "wrangler",
  "webpack",
  "parcel",
  "nitro",
  "http.server",
  "uvicorn",
  "gunicorn",
  "hugo",
  "caddy",
  "nginx",
  "php",
];

const GENERIC_RUNNERS = new Set([
  "node",
  "nodejs",
  "npm",
  "npx",
  "pnpm",
  "yarn",
  "python",
  "python3",
  "pythonw",
  "bun",
]);

function toolStem(token: string): string {
  const base = token.split(/[\\/]/).pop() || token;
  return base.toLowerCase().replace(/\.(exe|cmd|bat|ps1|mjs|cjs|js|ts|py)$/i, "");
}

/** A discovered name like `node-3000` or `python-8765`. The port is already in the URL. */
export function isGeneratedName(name: string, port = 0): boolean {
  if (!name) return false;
  if (port > 0 && name.endsWith("-" + port)) return true;
  return /-\d{4,5}$/.test(name);
}

/** Framework or tool inside a command line (`vite`, `vinxi`, `http.server`). */
export function frameworkFromCommand(command?: string[], exePath?: string): string {
  const argv = command ?? [];
  for (let i = 0; i < argv.length - 1; i++) {
    if (argv[i] === "-m" || argv[i] === "--module") {
      const mod = argv[i + 1].toLowerCase().replace(/\.py$/, "");
      if (FRAMEWORKS.includes(mod)) return mod;
      if (mod && !mod.startsWith("-") && !GENERIC_RUNNERS.has(mod)) return mod;
    }
  }
  const segments: string[] = [];
  for (const blob of [...argv, exePath || ""]) {
    if (!blob) continue;
    for (const seg of blob.split(/[\\/]/)) {
      const bare = toolStem(seg);
      if (!bare) continue;
      segments.push(bare);
      const at = bare.indexOf("@");
      if (at > 0) segments.push(bare.slice(0, at));
    }
  }
  for (const fw of FRAMEWORKS) {
    if (segments.includes(fw)) return fw;
  }
  const stem = toolStem(exePath || argv[0] || "");
  if (stem && !GENERIC_RUNNERS.has(stem)) return stem;
  return "";
}

function serverish(c: Card): boolean {
  return c.kind === "server" || c.kind === "folder-server";
}

/** The bit after `project /` on a card. Servers use the branch; runs keep their name. */
export function cardSubtitle(c: Card): string {
  const branch = c.worktree?.branch || c.worktree?.label || "";
  if (serverish(c) && branch) return branch;
  if (c.name && c.name !== c.project && !isGeneratedName(c.name, c.port)) return c.name;
  return "";
}

/** Variant, or the tool in the command (`solidstart`, `http.server`). Sits with the status pill. */
export function cardKindTag(c: Card): string {
  if (c.variant) return c.variant;
  return frameworkFromCommand(c.command, c.exePath);
}

/** Tooltip explaining whether the kind badge is a framework/variant or a fallback executable. */
export function cardKindTagTitle(c: Card): string {
  if (c.variant) return `Framework: ${c.variant}`;
  const tag = frameworkFromCommand(c.command, c.exePath);
  if (!tag) return "";
  return FRAMEWORKS.includes(tag) ? `Framework: ${tag}` : `Executable: ${tag}`;
}

/** Extra names that are not the title, the branch, or the kind tag. */
export function cardTags(c: Card): string[] {
  const tags: string[] = [];
  const branch = c.worktree?.branch || c.worktree?.label || "";
  if (!serverish(c) && branch) tags.push(branch);
  const framework = frameworkFromCommand(c.command, c.exePath);
  const subtitle = cardSubtitle(c);
  if (
    c.name &&
    c.name !== c.project &&
    c.name !== c.variant &&
    c.name !== framework &&
    c.name !== branch &&
    c.name !== subtitle &&
    !isGeneratedName(c.name, c.port)
  )
    tags.push(c.name);
  const seen = new Set<string>();
  return tags.filter((tag) => {
    const key = tag.toLowerCase();
    if (!tag || seen.has(key)) return false;
    seen.add(key);
    return true;
  });
}

/** Second line under the project name: branch, then a card name such as `web`. */
export function cardSecondLine(c: Card): string {
  const parts: string[] = [];
  const sub = cardSubtitle(c);
  if (sub) parts.push(sub);
  for (const tag of cardTags(c)) {
    if (!parts.some((part) => part.toLowerCase() === tag.toLowerCase())) parts.push(tag);
  }
  return parts.join(" · ");
}

export function fmtDuration(sec: number): string {
  if (!isFinite(sec) || sec < 0) sec = 0;
  sec = Math.floor(sec);
  const d = Math.floor(sec / 86400);
  const h = Math.floor((sec % 86400) / 3600);
  const m = Math.floor((sec % 3600) / 60);
  const s = sec % 60;
  const pad = (n: number) => String(n).padStart(2, "0");
  if (d) return `${d}d ${h}h ${pad(m)}m`;
  if (h) return `${h}h ${pad(m)}m ${pad(s)}s`;
  if (m) return `${m}m ${pad(s)}s`;
  return `${s}s`;
}

export function fmtTime(iso: string): string {
  if (!iso) return "—";
  const d = new Date(iso);
  if (isNaN(d.getTime())) return iso;
  return d.toLocaleString(undefined, { dateStyle: "medium", timeStyle: "medium" });
}

export function fmtAgo(iso: string, now: number): string {
  if (!iso) return "—";
  const t = new Date(iso).getTime();
  if (isNaN(t)) return iso;
  const s = Math.max(0, Math.round((now - t) / 1000));
  if (s < 5) return "just now";
  if (s < 60) return `${s}s ago`;
  if (s < 3600) return `${Math.floor(s / 60)}m ago`;
  if (s < 86400) return `${Math.floor(s / 3600)}h ago`;
  return `${Math.floor(s / 86400)}d ago`;
}

/** The status shown on a badge: push hand-off wins while it is in flight. */
export function badgeStatus(c: Card): string {
  const p = c.pushState || c.push?.state || "idle";
  if (p === "push-waiting" || p === "claimed") return p;
  if (c.stale && !isLive(c)) return "stale";
  return c.status;
}

export function launchedBy(c: Card): string {
  const i = c.initiator;
  if (!i) return "—";
  if (i.harness && i.chatId) return `${i.harness}:${i.chatId}`;
  if (i.terminal) return i.terminal;
  return i.via ? `via ${i.via}` : "—";
}
