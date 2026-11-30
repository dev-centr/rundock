import { Show, createSignal } from "solid-js";
import { DEVCENTR_DOWNLOAD, DEVCENTR_SITE, InstallResult, installDevCentr, openUrl } from "../api";
import Modal from "./Modal";

/** Shown when "Open in DevCentr" is clicked and DevCentr is not installed. */
export default function DevCentrModal(props: { onClose: () => void }) {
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
    <Modal
      title="Get DevCentr"
      onClose={props.onClose}
      footer={
        <>
          <button class="btn" onClick={() => openUrl(DEVCENTR_SITE)}>
            Visit devcentr.org
          </button>
          <button class="btn btn-primary" disabled={busy() || !!result()?.started} onClick={install}>
            {busy() ? "Checking your system…" : result()?.started ? "Installing…" : "Install DevCentr"}
          </button>
        </>
      }
    >
      <div class="invite">
        <p class="invite-lead">
          <strong>DevCentr</strong> is the development center Rundock belongs to: open this repository there to see
          its worktrees, tasks, toolchains, and history next to the runs you dock here.
        </p>
        <p class="muted">
          DevCentr isn't installed on this computer yet. Install it and the <em>Open in DevCentr</em> button will jump
          straight to this repo.
        </p>
        <Show when={result()}>
          {(r) => (
            <div class={`notice ${r().started ? "notice-ok" : "notice-info"}`}>
              <p>{r().message}</p>
              <Show when={r().command}>
                <code class="cmd">{r().command}</code>
              </Show>
              <Show when={!r().started}>
                <button class="btn btn-small" onClick={() => openUrl(r().url || DEVCENTR_DOWNLOAD)}>
                  Open the Download page
                </button>
              </Show>
            </div>
          )}
        </Show>
        <Show when={err()}>
          <div class="notice notice-err">{err()}</div>
        </Show>
      </div>
    </Modal>
  );
}
