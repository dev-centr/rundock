import { Card, badgeStatus } from "../api";

const labels: Record<string, string> = {
  running: "Running",
  starting: "Starting",
  stopped: "Stopped",
  frozen: "Frozen",
  exited: "Exited",
  succeeded: "Passed",
  failed: "Failed",
  stale: "Stale",
  "push-waiting": "Push waiting",
  claimed: "Pushing",
};

export function StatusBadge(props: { card: Card }) {
  const s = () => badgeStatus(props.card);
  return (
    <span class={`badge status-${s()}`} title={`status: ${props.card.status}; push: ${props.card.pushState || "idle"}`}>
      <span class="badge-dot" />
      {labels[s()] ?? s()}
    </span>
  );
}

export function SubsBadge(props: { card: Card }) {
  const total = () => props.card.subscribers?.length ?? 0;
  const on = () => props.card.connectedSubscribers ?? 0;
  return (
    <span
      class={`badge subs ${on() > 0 ? "subs-on" : ""}`}
      title={`${on()} connected of ${total()} subscribed chat${total() === 1 ? "" : "s"}`}
    >
      <svg width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" aria-hidden="true">
        <circle cx="6" cy="5.5" r="2.5" />
        <path d="M1.5 13.5c.6-2.4 2.3-3.6 4.5-3.6s3.9 1.2 4.5 3.6" />
        <circle cx="11.5" cy="6" r="2" />
        <path d="M11 9.9c1.8 0 3 .9 3.5 3" />
      </svg>
      {on()}/{total()}
    </span>
  );
}
