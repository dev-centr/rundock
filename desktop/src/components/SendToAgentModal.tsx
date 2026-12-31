import { Show, createEffect, createMemo, createSignal } from "solid-js";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import {
  Dialog,
  DialogBody,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  StableOptionPanel,
  StableOptionPanels,
} from "~/components/ui/dialog";
import { Tabs, TabsList, TabsTrigger } from "~/components/ui/tabs";
import { Tip } from "~/components/ui/tooltip";
import { Card, cardAction, joinCommand, sendAgentBusPrompt } from "../api";
import { queueRefresh } from "../store";

export type SendToAgentTab = "push" | "restart";

export function buildRestartPrompt(c: Card): string {
  const dir = c.worktree?.path || c.cwd || ".";
  const portHint = c.port ? ` --port ${c.port}` : "";
  const cmd = c.command?.length ? joinCommand(c.command) : "pnpm dev --port {port}";
  const stopHint = c.pid ? `PID ${c.pid}` : `the process on port ${c.port || "?"}`;
  return [
    `This server (${c.project}${c.port ? ` on port ${c.port}` : ""}) is currently running outside Rundock, so Rundock cannot capture its logs.`,
    `Please stop ${stopHint} and restart it through Rundock so you keep your handle and logs are captured:`,
    ``,
    `rundock ensure --project "${c.project}"${portHint} -- ${cmd}`,
    `(working directory: ${dir})`,
  ].join("\n");
}

/**
 * Tabbed modal for sending actions to an agent chat (Push changes / Restart in Rundock).
 * Uses StableOptionPanels inside DialogBody so tab switches never change dialog height.
 */
export default function SendToAgentModal(props: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  card: Card;
  initialTab?: SendToAgentTab;
  onError: (m: string) => void;
}) {
  const [tab, setTab] = createSignal<SendToAgentTab>(props.initialTab ?? "push");
  const [busy, setBusy] = createSignal(false);
  const [copied, setCopied] = createSignal(false);
  const [busMsg, setBusMsg] = createSignal<string | null>(null);
  const [busErr, setBusErr] = createSignal<string | null>(null);

  createEffect(() => {
    if (props.open) {
      setTab(props.initialTab ?? "push");
      setCopied(false);
      setBusMsg(null);
      setBusErr(null);
    }
  });

  const c = () => props.card;
  const promptText = createMemo(() => buildRestartPrompt(c()));

  const connectedSub = createMemo(() =>
    (c().subscribers ?? []).find((s) => s.status === "connected" && s.harness && s.chatId) ?? null,
  );

  const busTarget = createMemo(() => {
    const ini = c().initiator;
    if (ini?.starterHarness && ini?.starterChatId) {
      return { harness: ini.starterHarness, chatId: ini.starterChatId, source: "starter process" };
    }
    const sub = connectedSub();
    if (sub) {
      return { harness: sub.harness, chatId: sub.chatId, source: "connected subscriber" };
    }
    return null;
  });

  const pushing = () => c().pushState === "push-waiting" || c().pushState === "claimed";

  const handleRequestPush = async () => {
    setBusy(true);
    try {
      await cardAction(c(), "push");
      queueRefresh(30);
      props.onOpenChange(false);
    } catch (e) {
      props.onError(String(e));
    } finally {
      setBusy(false);
    }
  };

  const handleCopyPrompt = async () => {
    try {
      await navigator.clipboard.writeText(promptText());
      setCopied(true);
      window.setTimeout(() => setCopied(false), 2000);
    } catch (e) {
      props.onError(`Could not copy prompt: ${String(e)}`);
    }
  };

  const handleSendViaBus = async () => {
    const target = busTarget();
    if (!target) return;
    setBusy(true);
    setBusMsg(null);
    setBusErr(null);
    try {
      const res = await sendAgentBusPrompt(target.harness, target.chatId, promptText(), c().worktree?.path || c().cwd);
      setBusMsg(res);
    } catch (e) {
      setBusErr(String(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Dialog open={props.open} onOpenChange={props.onOpenChange}>
      <DialogContent class="max-w-xl">
        <DialogHeader class="shrink-0">
          <DialogTitle class="font-display">Send to Agent</DialogTitle>
          <DialogDescription>
            Coordinate with a coding agent chat for <strong class="text-foreground">{c().project}</strong> ({c().id}).
          </DialogDescription>
        </DialogHeader>

        <Tabs value={tab()} onChange={(v) => setTab(v as SendToAgentTab)} class="flex min-h-0 flex-1 flex-col gap-3">
          <TabsList class="grid w-full shrink-0 grid-cols-2">
            <TabsTrigger value="push">Push changes</TabsTrigger>
            <TabsTrigger value="restart">Restart in Rundock</TabsTrigger>
          </TabsList>

          <DialogBody>
            <StableOptionPanels scope="send-to-agent" active={tab()}>
              <StableOptionPanel value="push" class="space-y-3">
                <p class="text-sm text-muted-foreground">
                  Hands a <strong class="text-foreground">push lock</strong> to the most recently active connected agent chat subscribed to this card. The agent receives the offer on its next poll, commits/pushes cleanly, and reports success or hands the lock to the next chat.
                </p>
                <div class="rounded-md border border-border-subtle bg-surface-2/60 p-3 text-xs">
                  <div class="flex flex-wrap items-center justify-between gap-2">
                    <span class="font-medium text-foreground">Connected subscribers</span>
                    <Badge round variant={c().connectedSubscribers > 0 ? "running" : "stopped"}>
                      {c().connectedSubscribers} connected
                    </Badge>
                  </div>
                  <Show
                    when={connectedSub()}
                    fallback={
                      <p class="mt-1.5 text-muted-foreground">
                        No connected agent chat is currently subscribed to this card. You can still trigger a push offer, or copy the prompt from the other tab.
                      </p>
                    }
                  >
                    {(s) => (
                      <p class="mt-1.5 font-mono text-muted-foreground">
                        Next offer: <span class="text-foreground">{s().harness}:{s().chatId}</span>
                      </p>
                    )}
                  </Show>
                </div>
                <div class="flex items-center justify-end">
                  <Button
                    disabled={busy() || pushing()}
                    onClick={() => void handleRequestPush()}
                  >
                    {pushing() ? `Push ${c().pushState}` : busy() ? "Requesting…" : "Request push"}
                  </Button>
                </div>
              </StableOptionPanel>

              <StableOptionPanel value="restart" class="space-y-3">
                <p class="text-sm text-muted-foreground">
                  Restarting an externally launched server inside Rundock directly can break an agent's active process handle. Send this prompt to the agent so it cleanly restarts the server through Rundock and keeps tracking it.
                </p>
                <pre class="max-h-40 overflow-auto whitespace-pre-wrap break-words rounded-md border border-border-subtle bg-surface-0 p-3 font-mono text-xs text-foreground">
                  {promptText()}
                </pre>
                <Show when={busMsg()}>
                  <p role="status" class="rounded-md border border-status-running/40 bg-status-running/10 px-3 py-2 text-xs text-foreground">
                    {busMsg()}
                  </p>
                </Show>
                <Show when={busErr()}>
                  <p role="alert" class="rounded-md border border-status-error/40 bg-status-error/10 px-3 py-2 text-xs text-status-error">
                    {busErr()}
                  </p>
                </Show>
                <div class="flex flex-wrap items-center justify-between gap-2">
                  <span class="text-xs text-muted-foreground">
                    <Show
                      when={busTarget()}
                      fallback="No harness chat detected — copy and paste into your agent chat."
                    >
                      {(t) => (
                        <>
                          Detected {t().source}: <code class="font-mono text-foreground">{t().harness}:{t().chatId}</code>
                        </>
                      )}
                    </Show>
                  </span>
                  <div class="flex items-center gap-2">
                    <Button variant="outline" size="sm" onClick={() => void handleCopyPrompt()}>
                      {copied() ? "Copied!" : "Copy prompt"}
                    </Button>
                    <Tip
                      text={
                        busTarget()
                          ? `Send via agent-bus to ${busTarget()!.harness}:${busTarget()!.chatId}`
                          : "No harness chat detected for agent-bus delivery"
                      }
                    >
                      <Button
                        size="sm"
                        disabled={busy() || !busTarget()}
                        onClick={() => void handleSendViaBus()}
                      >
                        {busy() ? "Sending…" : "Send via Agent Bus"}
                      </Button>
                    </Tip>
                  </div>
                </div>
              </StableOptionPanel>
            </StableOptionPanels>
          </DialogBody>
        </Tabs>

        <DialogFooter class="shrink-0">
          <Button variant="outline" onClick={() => props.onOpenChange(false)}>
            Close
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
