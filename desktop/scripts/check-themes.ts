import { parseHsl } from "../../theme-engine/src/color.ts";
import {
  COMPONENT_SPECS,
  CONVERT_TARGETS,
  DUI_FIELDS,
  DUO_PATTERNS,
  PRESETS,
  SOLID_UI_ALIASES,
  SOLO_PATTERNS,
  contrastIssues,
  convertTheme,
  generateDuo,
  generateSolo,
  parseThemeDocuments,
  partToken,
  resolveTheme,
  serializeComponentSpecs,
  serializeTheme,
} from "../../theme-engine/src/index.ts";

let failed = 0;

if (!serializeComponentSpecs().includes('"kind": "components"')) {
  console.error("component specification did not serialize");
  failed++;
}
for (const component of COMPONENT_SPECS) {
  for (const part of component.parts) {
    if (partToken(component.id, part.id) !== part.token) {
      console.error(`part ${component.id}.${part.id} did not resolve`);
      failed++;
    }
  }
}
for (const alias of SOLID_UI_ALIASES) partToken(alias.component, alias.part);
for (const field of DUI_FIELDS) partToken(field.component, field.part);
function report(label: string, tokens: Parameters<typeof contrastIssues>[0]) {
  for (const issue of contrastIssues(tokens)) {
    console.error(`${label}: ${issue.pair} is ${issue.ratio.toFixed(2)} (needs ${issue.minimum})`);
    failed++;
  }
}

for (const theme of PRESETS) {
  report(`${theme.name} ${theme.scheme}`, theme.tokens);
  const parsed = parseThemeDocuments(serializeTheme(theme))[0];
  if (!parsed || parsed.name !== theme.name || parsed.scheme !== theme.scheme || parsed.tokens.copper !== theme.tokens.copper) {
    console.error(`round-trip failed for ${theme.id}`);
    failed++;
  }
  if (theme.id === "dusk" || theme.id === "day") {
    for (const [key, value] of Object.entries(theme.tokens)) {
      if (key.startsWith("status")) continue;
      const sat = parseHsl(value).s;
      if (sat > 12) {
        console.error(`${theme.id} ${key} saturation ${sat} is too strong for a near-neutral theme`);
        failed++;
      }
    }
  }
  const painted = resolveTheme(theme);
  if (painted.copper !== theme.tokens.copper) {
    console.error(`${theme.id} resolved away from its authored tokens`);
    failed++;
  }
  for (const target of CONVERT_TARGETS) {
    const text = convertTheme(theme, target.id);
    if (!text.trim()) {
      console.error(`${theme.id} ${target.id} converter was empty`);
      failed++;
    }
  }
}

const dusk = PRESETS.find((theme) => theme.id === "dusk")!;
const duskTint = resolveTheme(dusk, ["#c45050"]);
report("dusk tint", duskTint);
if (duskTint.surface0 === dusk.tokens.surface0) {
  console.error("dusk tint did not move the ground");
  failed++;
}
if (duskTint.statusError !== dusk.tokens.statusError) {
  console.error("dusk tint recolored the failure hue");
  failed++;
}

const paper = PRESETS.find((theme) => theme.id === "paper")!;
const paperAccent = resolveTheme(paper, ["#2255aa"]);
report("paper accent", paperAccent);
if (paperAccent.surface0 !== paper.tokens.surface0) {
  console.error("paper accent recolored the ground");
  failed++;
}
if (paperAccent.copper === paper.tokens.copper) {
  console.error("paper accent did not move the accent");
  failed++;
}

const pastels = PRESETS.find((theme) => theme.id === "pastels-light")!;
report("pastels rehue", resolveTheme(pastels, ["#d8b4fe", "#99f6e4", "#fecdd3"]));

const leather = PRESETS.find((theme) => theme.id === "leather-dark")!;
const shifted = resolveTheme(leather, [leather.recipe!.colors[0], "#2255aa"]);
if (shifted.copper === leather.tokens.copper) {
  console.error("leather dark did not re-derive from a new accent");
  failed++;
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
    report(`solo ${pattern.id} ${seed} light`, modes.light);
    report(`solo ${pattern.id} ${seed} dark`, modes.dark);
  }
}

for (const pattern of DUO_PATTERNS) {
  const modes = generateDuo(pattern.id, "#243044", "#c4622d");
  if (!modes) {
    console.error(`no duo ${pattern.id}`);
    failed++;
    continue;
  }
  report(`duo ${pattern.id} light`, modes.light);
  report(`duo ${pattern.id} dark`, modes.dark);
}

const pair = parseThemeDocuments(JSON.stringify({
  rundockTheme: 1,
  name: "Old",
  modes: { light: PRESETS[0].tokens, dark: PRESETS[1].tokens },
}));
if (pair.length !== 2 || pair[0].scheme !== "light" || pair[1].scheme !== "dark") {
  console.error("a pair file should become two themes");
  failed++;
}

if (failed) {
  console.error(`${failed} theme checks failed`);
  process.exit(1);
}
console.log("theme contrast ok");
