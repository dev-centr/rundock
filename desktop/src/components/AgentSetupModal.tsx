import { For, Show, createEffect, createMemo, createSignal } from "solid-js";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Dialog, DialogBody, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "~/components/ui/dialog";
import { Separator } from "~/components/ui/separator";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "~/components/ui/tabs";
import { McpSetupInfo, McpTestResult, mcpSetupInfo, openUrl, testMcpServer } from "../api";
import { cn } from "~/lib/utils";

function quoteShellArg(arg: string): string {
  return /\s/.test(arg) ? `"${arg.replace(/"/g, '\\"')}"` : arg;
}

function encodeBase64Utf8(str: string): string {
  const bytes = new TextEncoder().encode(str);
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin);
}

/** Guided MCP setup dialog: lead with "tell your agent to install it", with CLI/deeplink and JSON fallbacks. */
export default function AgentSetupModal(props: {
  open: boolean;
  onOpenChange: (o: boolean) => void;
  onError: (m: string) => void;
}) {
  const [info, setInfo] = createSignal<McpSetupInfo | null>(null);
  const [tab, setTab] = createSignal("prompt");
  const [copied, setCopied] = createSignal<string | null>(null);
  const [testing, setTesting] = createSignal(false);
  const [testResult, setTestResult] = createSignal<McpTestResult | null>(null);

  createEffect(() => {
    if (!props.open) return;
    void mcpSetupInfo()
      .then((res) => setInfo(res))
      .catch(() => setInfo(null));
  });

  const commandToken = createMemo(() => info()?.command || "rundock");
  const shellCmd = createMemo(() => `${quoteShellArg(commandToken())} mcp`);

  const agentPrompt = createMemo(() => {
    const cmd = shellCmd();
    return [
      `Install the Rundock MCP server in this coding agent/editor using the local stdio command \`${cmd}\` (server name: \`rundock\`).`,
      "",
      "After adding it, verify the connection by calling `rundock_status` and reading the `rundock://guide/agent` resource. Going forward, use Rundock MCP tools to dock dev servers, static folder servers, and CLI runs instead of starting long-running commands in raw terminals, and validate any `.devcentr.sdl` changes with `rundock_validate_manifest`.",
    ].join("\n");
  });

  const manualJson = createMemo(() =>
    JSON.stringify(
      {
        mcpServers: {
          rundock: {
            command: commandToken(),
            args: ["mcp"],
          },
        },
      },
      null,
      2,
    ),
  );

  const cursorDeeplink = createMemo(() => {
    const cfg = JSON.stringify({ command: commandToken(), args: ["mcp"] });
    return `https://cursor.com/en/install-mcp?name=rundock&config=${encodeURIComponent(encodeBase64Utf8(cfg))}`;
  });

  const cliRows = createMemo(() => {
    const cmd = quoteShellArg(commandToken());
    return [
      { id: "claude", label: "Claude Code", command: `claude mcp add --transport stdio rundock -- ${cmd} mcp` },
      { id: "codex", label: "Codex CLI", command: `codex mcp add rundock -- ${cmd} mcp` },
      { id: "gemini", label: "Gemini CLI", command: `gemini mcp add rundock ${cmd} mcp` },
    ];
  });

  const copy = async (key: string, text: string) => {
    try {
      await navigator.clipboard.writeText(text);
      setCopied(key);
      window.setTimeout(() => setCopied((cur) => (cur === key ? null : cur)), 2000);
    } catch (e) {
      props.onError(`Could not copy to clipboard: ${String(e)}`);
    }
  };

  const runSelfTest = async () => {
    setTesting(true);
    try {
      const res = await testMcpServer();
      setTestResult(res);
    } catch (e) {
      setTestResult({
        ok: false,
        command: shellCmd(),
        serverName: null,
        serverVersion: null,
        protocolVersion: null,
        toolCount: 0,
        resourceCount: 0,
        tools: [],
        resources: [],
        error: String(e),
      });
    } finally {
      setTesting(false);
    }
  };

  return (
    <Dialog open={props.open} onOpenChange={props.onOpenChange}>
      <DialogContent maxHeight="90vh" class="max-w-2xl">
        <DialogHeader class="shrink-0">
          <DialogTitle>Connect your coding agent</DialogTitle>
          <DialogDescription>
            Rundock includes a built-in <strong class="font-medium text-foreground">Model Context Protocol (MCP)</strong> server so
            coding agents can dock servers, read logs, and write valid <code class="font-mono text-xs">.devcentr.sdl</code> files
            automatically.
          </DialogDescription>
        </DialogHeader>

        <div class="flex shrink-0 flex-wrap items-center justify-between gap-2 rounded-md border border-border-subtle bg-surface-2/60 px-3 py-2 text-xs">
          <div class="flex min-w-0 flex-wrap items-center gap-2">
            <span class="font-medium text-muted-foreground">Local MCP command</span>
            <code class="truncate rounded bg-surface-1 px-1.5 py-0.5 font-mono text-foreground">{shellCmd()}</code>
            <Show when={info()}>
              {(st) => (
                <Badge round variant={st().onPath ? "running" : "outline"} class="text-[10px]">
                  {st().onPath ? "on PATH" : "using full path"}
                </Badge>
              )}
            </Show>
          </div>
          <Button size="xs" variant="outline" disabled={testing()} onClick={() => void runSelfTest()}>
            {testing() ? "Testing…" : "Test MCP server"}
          </Button>
        </div>

        <Show when={testResult()}>
          {(res) => (
            <div
              role="status"
              class={cn(
                "shrink-0 rounded-md border px-3 py-2 text-xs",
                res().ok
                  ? "border-status-running/40 bg-status-running/10 text-foreground"
                  : "border-status-error/40 bg-status-error/10 text-status-error",
              )}
            >
              <Show
                when={res().ok}
                fallback={
                  <span>
                    <strong>MCP check failed:</strong> {res().error || "No response from rundock mcp."}
                  </span>
                }
              >
                <span>
                  <strong class="text-status-running">MCP server ready</strong> · {res().serverName} v{res().serverVersion} ·{" "}
                  {res().toolCount} tools, {res().resourceCount} guides available (protocol {res().protocolVersion}).
                </span>
              </Show>
            </div>
          )}
        </Show>

        <Tabs value={tab()} onChange={setTab} class="flex min-h-0 w-full flex-1 flex-col">
          <TabsList class="grid w-full shrink-0 grid-cols-3">
            <TabsTrigger value="prompt">Ask your agent</TabsTrigger>
            <TabsTrigger value="cli">CLI &amp; Cursor</TabsTrigger>
            <TabsTrigger value="manual">Manual JSON</TabsTrigger>
          </TabsList>

          <DialogBody class="mt-3">
            <TabsContent value="prompt" class="mt-0 space-y-3">
              <p class="text-sm text-muted-foreground">
                Skip editing config files by hand. Copy this prompt and paste it into{" "}
                <strong class="font-medium text-foreground">Claude Code, Cursor, Codex, Antigravity, VS Code</strong>, or any
                MCP-compatible agent — it will configure itself and verify the connection.
              </p>
              <div class="rounded-lg border border-border-strong/50 bg-surface-0 p-3">
                <pre class="whitespace-pre-wrap break-words font-mono text-xs leading-relaxed text-foreground">{agentPrompt()}</pre>
                <div class="mt-3 flex flex-wrap items-center justify-between gap-2 border-t border-border-subtle pt-2.5">
                  <span class="text-xs text-muted-foreground">Includes automatic verification via rundock_status</span>
                  <Button size="sm" onClick={() => void copy("prompt", agentPrompt())}>
                    {copied() === "prompt" ? "Copied prompt" : "Copy prompt"}
                  </Button>
                </div>
              </div>
              <ol class="grid grid-cols-1 gap-2 text-xs text-muted-foreground sm:grid-cols-3">
                <li class="rounded-md border border-border-subtle bg-surface-2/40 px-3 py-2">
                  <span class="font-semibold text-foreground">1. Copy prompt</span>
                  <p class="mt-0.5">Grab the setup instruction above.</p>
                </li>
                <li class="rounded-md border border-border-subtle bg-surface-2/40 px-3 py-2">
                  <span class="font-semibold text-foreground">2. Paste in chat</span>
                  <p class="mt-0.5">Your agent knows its own MCP config format.</p>
                </li>
                <li class="rounded-md border border-border-subtle bg-surface-2/40 px-3 py-2">
                  <span class="font-semibold text-foreground">3. Start docking</span>
                  <p class="mt-0.5">Servers and runs will appear right here.</p>
                </li>
              </ol>
            </TabsContent>

            <TabsContent value="cli" class="mt-0 space-y-3">
              <div class="flex flex-wrap items-center justify-between gap-3 rounded-md border border-border-subtle bg-surface-2/50 px-3.5 py-2.5">
                <div class="min-w-0 flex-1">
                  <div class="text-sm font-medium text-foreground">Cursor one-click install</div>
                  <p class="text-xs text-muted-foreground">Opens Cursor's MCP install prompt with Rundock pre-filled.</p>
                </div>
                <Button
                  size="sm"
                  variant="outline"
                  onClick={() => void openUrl(cursorDeeplink()).catch((e) => props.onError(String(e)))}
                >
                  Add to Cursor
                </Button>
              </div>

              <div class="space-y-2">
                <For each={cliRows()}>
                  {(row) => (
                    <div class="rounded-md border border-border-subtle bg-surface-0 px-3 py-2">
                      <div class="mb-1 flex items-center justify-between gap-2">
                        <span class="text-xs font-semibold text-foreground">{row.label}</span>
                        <Button size="xs" variant="link" onClick={() => void copy(row.id, row.command)}>
                          {copied() === row.id ? "Copied" : "Copy"}
                        </Button>
                      </div>
                      <code class="block break-all font-mono text-xs text-muted-foreground">{row.command}</code>
                    </div>
                  )}
                </For>
              </div>
            </TabsContent>

            <TabsContent value="manual" class="mt-0 space-y-3">
              <p class="text-sm text-muted-foreground">
                Every local MCP client uses the same stdio entry. Add this block to your client's MCP config (for example{" "}
                <code class="font-mono text-xs">~/.cursor/mcp.json</code>, <code class="font-mono text-xs">.vscode/mcp.json</code>, or{" "}
                <code class="font-mono text-xs">claude_desktop_config.json</code>):
              </p>
              <div class="relative rounded-lg border border-border-subtle bg-surface-0 p-3">
                <pre class="overflow-x-auto font-mono text-xs leading-relaxed text-foreground">{manualJson()}</pre>
                <div class="mt-2.5 flex justify-end border-t border-border-subtle pt-2">
                  <Button size="xs" variant="outline" onClick={() => void copy("json", manualJson())}>
                    {copied() === "json" ? "Copied JSON" : "Copy JSON"}
                  </Button>
                </div>
              </div>
              <Show when={info() && !info()!.onPath}>
                <p class="text-xs text-muted-foreground">
                  <strong class="font-medium text-foreground">Note:</strong> <code class="font-mono">rundock</code> wasn't detected on{" "}
                  <code class="font-mono">PATH</code> yet, so the snippet uses the full executable path. Once installed on{" "}
                  <code class="font-mono">PATH</code>, <code class="font-mono">"rundock"</code> works anywhere.
                </p>
              </Show>
            </TabsContent>

            <Separator />

            <div class="grid grid-cols-1 gap-2.5 text-xs sm:grid-cols-3">
              <div class="space-y-0.5">
                <div class="font-semibold text-foreground">Dock &amp; reuse servers</div>
                <p class="text-muted-foreground">
                  Agents reuse branch-matched dev servers and live-reloading static folders instead of starting duplicates.
                </p>
              </div>
              <div class="space-y-0.5">
                <div class="font-semibold text-foreground">Logs &amp; push hand-off</div>
                <p class="text-muted-foreground">
                  Read run output, stay subscribed while working, and claim Push requests without auto-killing your cards.
                </p>
              </div>
              <div class="space-y-0.5">
                <div class="font-semibold text-foreground">Format compliance</div>
                <p class="text-muted-foreground">
                  Ships the <code class="font-mono">.devcentr.sdl</code> guide and validator so agents follow Rundock's file format.
                </p>
              </div>
            </div>
          </DialogBody>
        </Tabs>

        <DialogFooter class="shrink-0">
          <Button variant="outline" onClick={() => props.onOpenChange(false)}>
            Done
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
