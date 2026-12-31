import { Badge } from "~/components/ui/badge";
import { Tooltip, TooltipContent, TooltipTrigger } from "~/components/ui/tooltip";
import { Card, badgeStatus } from "../api";
import { cn } from "~/lib/utils";

const labels: Record<string, string> = {
  running: "Running",
  starting: "Starting",
  stopped: "Stopped",
  frozen: "Paused",
  exited: "Exited",
  succeeded: "Passed",
  failed: "Failed",
  stale: "Stale",
  "push-waiting": "Push waiting",
  claimed: "Pushing",
};

type Variant = "running" | "paused" | "stopped" | "push" | "error";
const variants: Record<string, Variant> = {
  running: "running",
  succeeded: "running",
  starting: "push",
  frozen: "paused",
  stopped: "stopped",
  exited: "stopped",
  stale: "push",
  "push-waiting": "push",
  claimed: "push",
  failed: "error",
};

export function StatusBadge(props: { card: Card }) {
  const s = () => badgeStatus(props.card);
  const pulsing = () => ["starting", "push-waiting", "claimed"].includes(s());
  const isRunning = () => s() === "running";
  return (
    <Tooltip>
      <TooltipTrigger
        as={Badge}
        round
        variant={isRunning() ? "outline" : (variants[s()] ?? "stopped")}
        class={cn(isRunning() && "border-border-subtle bg-surface-2 text-foreground")}
      >
        <span
          class={cn(
            isRunning()
              ? "size-2 rounded-full bg-emerald-500 shadow-[0_0_6px_rgba(16,185,129,0.75)]"
              : "size-1.5 rounded-full bg-current",
            pulsing() && "animate-pulse-dot",
          )}
          aria-hidden="true"
        />
        {labels[s()] ?? s()}
      </TooltipTrigger>
      <TooltipContent>{`status: ${props.card.status === "frozen" ? "paused" : props.card.status}; push: ${props.card.pushState || "idle"}`}</TooltipContent>
    </Tooltip>
  );
}

export function SubsBadge(props: { card: Card }) {
  const total = () => props.card.subscribers?.length ?? 0;
  const on = () => props.card.connectedSubscribers ?? 0;
  return (
    <Tooltip>
      <TooltipTrigger
        as={Badge}
        round
        variant="subtle"
        class={cn(on() > 0 && "text-status-running")}
        aria-label={`${on()} of ${total()} chats connected`}
      >
        <svg width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" aria-hidden="true">
          <circle cx="6" cy="5.5" r="2.5" />
          <path d="M1.5 13.5c.6-2.4 2.3-3.6 4.5-3.6s3.9 1.2 4.5 3.6" />
          <circle cx="11.5" cy="6" r="2" />
          <path d="M11 9.9c1.8 0 3 .9 3.5 3" />
        </svg>
        {on()}/{total()}
      </TooltipTrigger>
      <TooltipContent>{`${on()} connected of ${total()} subscribed chat${total() === 1 ? "" : "s"}`}</TooltipContent>
    </Tooltip>
  );
}
