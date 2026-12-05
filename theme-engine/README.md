# @devcentr/theme-engine

A theme is one scheme: light or dark. A file records the paint, and, when the theme is built from colors, the one or two input colors and the pattern that derives the rest.

Rundock's desktop app uses this package. It is not published. The registry for a TypeScript package is npm, if it is published later.

## Theme file

```json5
{
  "themeEngine": 1,
  "name": "Leather",
  "scheme": "dark",
  "recipe": { "pattern": "ground-accent", "colors": ["#16120f", "#d39a62"] },
  "authoredColors": ["#16120f", "#d39a62"],
  "tokens": { "surface0": "25 12% 8%" }
}
```

`tokens` are HSL triplets (`H S% L%`). A theme with no `recipe` is a fixed palette. A theme with a recipe uses the hand-tuned tokens while the colors match `authoredColors`. A different color re-derives the palette.

An older pair file (`rundockTheme` with `modes.light` and `modes.dark`) is read as two themes.

## Presets

| Id | Scheme | Inputs | Look |
| --- | --- | --- | --- |
| `leather-light` | light | ground, accent | Parchment and copper |
| `leather-dark` | dark | ground, accent | Walnut and copper |
| `paper` | light | accent | White grayscale |
| `oled` | dark | accent | True black grayscale |
| `day` | light | tint | Cool near-neutral paper |
| `dusk` | dark | tint | Cool near-neutral charcoal |
| `pastels-light` | light | lilac, mint, blush | Soft pastel grounds |
| `pastels-dark` | dark | lilac, mint, blush | The same pastels on a soft dark ground |

Dusk is not brown. Leather is the brown one.

## Component specification

`serializeComponentSpecs()` writes the parts of a window, card, button, field, and the other controls, in this same file format. A part points at a theme token. It does not name a framework.

A kit binds its own names to those parts:

* **solid-ui** is the Kobalte kit styled like shadcn. It reads `--background`, `--primary`, and the rest. That map is `toSolidUi`.
* **Solid** is the framework. It has no theme file. A Solid app that does not use solid-ui takes the engine's CSS tokens (`toCss`) instead.
* **dui** binds `ThemeColors` to the same parts. dew is the display list under dui and has no theme file.
* A React kit would bind its own names the same way. The specification does not become a React component, or a Solid component.

## Converters

`convertTheme(doc, target)` writes one of:

* CSS custom properties, using the engine's token names
* solid-ui variables
* SCSS variables
* a XAML resource dictionary
* dui `ThemeColors` as D (`ColorRgba.rgb`)
* Android `colors.xml`
* SwiftUI `Color` values
* a W3C design-token document

Patterns for new themes: neutral, tinted, monochrome, analogous, complementary, split complementary, triadic, and the two-color layouts ground-and-accent, split roles, trade, and duotone.
