import { Show, createSignal } from "solid-js";
import { Button } from "~/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "~/components/ui/dialog";
import { DEVCENTR_DOWNLOAD, DEVCENTR_SITE, InstallResult, installDevCentr, openUrl } from "../api";
import { cn } from "~/lib/utils";

/** Shown when "Open in DevCentr" is clicked and DevCentr is not installed. */
export default function DevCentrModal(props: { open: boolean; onOpenChange: (o: boolean) => void }) {
  const [busy, setBusy] = createSignal(false);
  const [result, setResult] = createSignal<InstallResult | null>(null);
  const [err, setErr] = createSignal<string | null>(null);

  const install = async () => {
    setBusy(true);
    setErr(null);
    try {
      setResult(await installDevCentr());
    } catch (e) {
      setErr(String(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Dialog open={props.open} onOpenChange={props.onOpenChange}>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>Get DevCentr</DialogTitle>
          <DialogDescription>DevCentr isn't installed on this computer yet.</DialogDescription>
        </DialogHeader>
        <div class="space-y-3 text-sm">
          <p>
            <strong>DevCentr</strong> is the development center Rundock belongs to: open this repository there to see its
            worktrees, tasks, toolchains, and history next to the runs you dock here.
          </p>
          <p class="text-muted-foreground">
            Install it and <em>Open in DevCentr</em> will jump straight to this repo.
          </p>
          <Show when={result()}>
            {(r) => (
              <div
                role="status"
                class={cn(
                  "space-y-2 rounded-md border p-3",
                  r().started ? "border-status-running/40 bg-status-running/10" : "border-border-strong/50 bg-surface-2",
                )}
              >
                <p>{r().message}</p>
                <Show when={r().command}>
                  <code class="block break-all rounded bg-surface-1 px-2 py-1 font-mono text-xs">{r().command}</code>
                </Show>
                <Show when={!r().started}>
                  <Button size="sm" variant="outline" onClick={() => openUrl(r().url || DEVCENTR_DOWNLOAD)}>
                    Open the Download page
                  </Button>
                </Show>
              </div>
            )}
          </Show>
          <Show when={err()}>
            <div role="alert" class="rounded-md border border-status-error/40 bg-status-error/10 p-3 text-status-error">
              {err()}
            </div>
          </Show>
        </div>
        <DialogFooter>
          <Button variant="outline" onClick={() => openUrl(DEVCENTR_SITE)}>
            Visit devcentr.org
          </Button>
          <Button onClick={install} disabled={busy() || !!result()?.started}>
            {busy() ? "Checking your system…" : result()?.started ? "Installing…" : "Install DevCentr"}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
