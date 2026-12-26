import {
  allKeysSelected,
  pruneSelected,
  selectAllKeys,
  selectedLiveCount,
  toggleKey,
} from "../src/lib/archive-selection.ts";

function assert(cond: unknown, msg: string): asserts cond {
  if (!cond) throw new Error(msg);
}

const keys = ["a", "b", "c"];
let selected = new Set<string>();

selected = toggleKey(selected, "a");
assert(selected.has("a") && selected.size === 1, "toggle on adds a key");
selected = toggleKey(selected, "a");
assert(!selected.has("a") && selected.size === 0, "toggle off removes a key");

selected = selectAllKeys(keys);
assert(allKeysSelected(keys, selected), "select all marks every visible archive");
assert(!allKeysSelected([], selected), "empty list is never all-selected");
assert(selectedLiveCount(selected, ["a", "c"]) === 2, "count ignores keys that are gone");

selected = pruneSelected(selected, ["b"]);
assert(selected.size === 1 && selected.has("b"), "prune drops cards that left the archive");

selected = toggleKey(selected, "c");
assert(!allKeysSelected(keys, selected), "partial selection is not select-all");

console.log("archive-selection checks passed");
