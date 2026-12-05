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
| `paper` | light | none | White grayscale |
| `oled` | dark | none | True black grayscale |
| `day` | light | none | Cool near-neutral paper |
| `dusk` | dark | none | Cool near-neutral charcoal |

Dusk is not brown. Leather is the brown one.

## Converters

`convertTheme(doc, target)` writes one of:

* CSS custom properties
* SCSS variables
* a XAML resource dictionary
* dui `ThemeColors` as D (`ColorRgba.rgb`). dew is the display list under dui and has no stylesheet of its own
* Android `colors.xml`
* SwiftUI `Color` values
* a W3C design-token document

Patterns for new themes: neutral, tinted, monochrome, analogous, complementary, split complementary, triadic, and the two-color layouts ground-and-accent, split roles, trade, and duotone.
