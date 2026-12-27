import { resolveListeningStatus } from "../src/lib/listen-status.ts";

function assert(cond: unknown, msg: string): asserts cond {
  if (!cond) throw new Error(msg);
}

const both = resolveListeningStatus("connected", true, true);
assert(both.label === "Listening" && both.dotTone === "running", "both enabled should listen");
assert(both.tooltip.includes("servers and binary runs"), "both tooltip mentions servers and binary runs");

const srvOnly = resolveListeningStatus("connected", true, false);
assert(srvOnly.label === "Listening" && srvOnly.dotTone === "running", "servers only should listen");
assert(srvOnly.tooltip.includes("servers") && !srvOnly.tooltip.includes("binary"), "servers-only tooltip");

const binOnly = resolveListeningStatus("connected", false, true);
assert(binOnly.label === "Listening" && binOnly.dotTone === "running", "binaries only should listen");
assert(binOnly.tooltip.includes("binary runs") && !binOnly.tooltip.includes("servers"), "binaries-only tooltip");

const none = resolveListeningStatus("connected", false, false);
assert(none.label === "Not listening" && none.dotTone === "stopped", "neither enabled should be Not listening");

const starting = resolveListeningStatus("connecting", true, false);
assert(starting.label === "Starting…" && starting.dotTone === "push", "connecting state");

const reconnecting = resolveListeningStatus("reconnecting", true, false);
assert(reconnecting.label === "Reconnecting…" && reconnecting.dotTone === "push", "reconnecting state");

const offline = resolveListeningStatus("offline", true, false);
assert(offline.label === "Offline" && offline.dotTone === "error", "offline state");

console.log("listen-status checks passed");
