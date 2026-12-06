import type { DiscoveryRuleEntry } from "../api";

/** Verdict of one folder prefix against the active include/exclude rules. */
export interface PrefixVerdict {
  /** Null when no rule covers this prefix. */
  action: "include" | "exclude" | null;
  /** Expanded path of the longest matching rule, when there is one. */
  rulePath: string;
}

function looksLikeWindows(path: string): boolean {
  return path.includes("\\") || /^[A-Za-z]:/.test(path);
}

/** Same normalization the engine uses in `canonicalForMatch`. */
export function canonicalDiscoveryPath(path: string): string {
  let s = path.trim().replace(/\\/g, "/");
  while (s.length > 1 && s.endsWith("/") && !(s.length === 3 && s[1] === ":")) {
    s = s.slice(0, -1);
  }
  return looksLikeWindows(path) ? s.toLowerCase() : s;
}

function pathMatchesPrefix(target: string, prefix: string): boolean {
  const fold = looksLikeWindows(target) || looksLikeWindows(prefix);
  const t = fold ? canonicalDiscoveryPath(target).toLowerCase() : canonicalDiscoveryPath(target);
  const p = fold ? canonicalDiscoveryPath(prefix).toLowerCase() : canonicalDiscoveryPath(prefix);
  if (!t || !p) return false;
  if (t === p) return true;
  if (p.endsWith("/")) return t.startsWith(p);
  return t.startsWith(`${p}/`);
}

/**
 * Longest matching prefix wins. An equal-length include beats an exclude,
 * matching `evaluateDiscoveryPath`.
 */
export function verdictForPrefix(target: string, rules: readonly DiscoveryRuleEntry[]): PrefixVerdict {
  let best: PrefixVerdict = { action: null, rulePath: "" };
  let bestLen = 0;
  for (const rule of rules) {
    if (rule.action !== "include" && rule.action !== "exclude") continue;
    const prefix = rule.expandedPath || rule.path;
    if (!prefix || !pathMatchesPrefix(target, prefix)) continue;
    const fold = looksLikeWindows(target) || looksLikeWindows(prefix);
    const len = (fold ? canonicalDiscoveryPath(prefix).toLowerCase() : canonicalDiscoveryPath(prefix)).length;
    if (len > bestLen || (len === bestLen && rule.action === "include")) {
      bestLen = len;
      best = { action: rule.action, rulePath: prefix };
    }
  }
  return best;
}
