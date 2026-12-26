/** Immutable helpers for multi-select on Stopped and Archived cards. */

export function toggleKey(selected: ReadonlySet<string>, key: string): Set<string> {
  const next = new Set(selected);
  if (next.has(key)) next.delete(key);
  else next.add(key);
  return next;
}

export function selectAllKeys(keys: readonly string[]): Set<string> {
  return new Set(keys);
}

export function allKeysSelected(keys: readonly string[], selected: ReadonlySet<string>): boolean {
  return keys.length > 0 && keys.every((k) => selected.has(k));
}

export function pruneSelected(selected: ReadonlySet<string>, liveKeys: Iterable<string>): Set<string> {
  const live = liveKeys instanceof Set ? liveKeys : new Set(liveKeys);
  return new Set([...selected].filter((k) => live.has(k)));
}

export function selectedLiveCount(selected: ReadonlySet<string>, liveKeys: Iterable<string>): number {
  return pruneSelected(selected, liveKeys).size;
}
