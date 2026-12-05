import { contrastIssues, parseThemeDocument, serializeTheme, BUILTIN_PACKS } from "../src/lib/theme-packs.ts";
import { DUO_PATTERNS, SOLO_PATTERNS, generateDuo, generateSolo } from "../src/lib/theme-generate.ts";

let failed = 0;
function report(issues: string[]) {
  for (const issue of issues) {
    console.error(issue);
    failed++;
  }
}

for (const pack of BUILTIN_PACKS) {
  report(contrastIssues(pack.modes.light, `${pack.name} light`));
  report(contrastIssues(pack.modes.dark, `${pack.name} dark`));
  const parsed = parseThemeDocument(serializeTheme({ rundockTheme: 1, name: pack.name, modes: pack.modes }));
  if (parsed.name !== pack.name || parsed.modes.light.copper !== pack.modes.light.copper) {
    console.error(`round-trip failed for ${pack.name}`);
    failed++;
  }
}

const seeds = ["#2563eb", "#f5d90a", "#111111", "#e11d48"];
for (const seed of seeds) {
  for (const pattern of SOLO_PATTERNS) {
    const modes = generateSolo(pattern.id, seed);
    if (!modes) {
      console.error(`no solo ${pattern.id} ${seed}`);
      failed++;
      continue;
    }
    report(contrastIssues(modes.light, `solo ${pattern.id} ${seed} light`));
    report(contrastIssues(modes.dark, `solo ${pattern.id} ${seed} dark`));
  }
}

for (const pattern of DUO_PATTERNS) {
  const modes = generateDuo(pattern.id, "#243044", "#c4622d");
  if (!modes) {
    console.error(`no duo ${pattern.id}`);
    failed++;
    continue;
  }
  report(contrastIssues(modes.light, `duo ${pattern.id} light`));
  report(contrastIssues(modes.dark, `duo ${pattern.id} dark`));
}

if (failed) {
  console.error(`${failed} theme issues`);
  process.exit(1);
}
console.log("theme contrast ok");
