# Corbro logo guidelines

**Idea:** a square cut on the diagonal, its bottom-right corner slid outward. It is the panel that slips out of the screen corner, and it is the same gesture the app makes.

## Files

| File | Use |
|---|---|
| `corbro-mark.svg` | Symbol on light backgrounds (ink body, blue slid corner) |
| `corbro-mark-reversed.svg` | Symbol on dark backgrounds |
| `corbro-horizontal.svg` / `-reversed.svg` | Symbol + wordmark, default lockup |
| `corbro-stacked.svg` / `-reversed.svg` | Symbol above wordmark, for square spaces |
| `corbro-wordmark.svg` | Wordmark alone |
| `corbro-app-icon.svg` | macOS app icon master (1024). Copy lives in `assets/icon.svg` |
| `corbro-menubar.svg` | Menu bar template icon. PNGs: `assets/trayTemplate.png`, `trayTemplate@2x.png` |
| `export/` | One-colour black, white and blue versions, square avatar version |
| `presentation.html`, `slides/` | Presentation board with mockups |

## Colour

| Name | HEX | Use |
|---|---|---|
| Ink | `#14151a` | Symbol body, wordmark on light |
| Accent | `#4f6bff` | The slid corner, UI accent |
| Paper | `#f4f4f7` | Symbol body and wordmark on dark |
| Accent on dark | `#6a82ff` | The slid corner on dark backgrounds |

Contrast: Ink on white 18.2:1. Paper on Ink 16.6:1. Accent on white 4.3:1 and on Ink 4.2:1, which is fine for a graphic but not for small body text. Use Accent on dark (5.4:1 on Ink) for text on dark. CMYK and Pantone values are not defined; set them with the printer if print is needed.

## One-colour use

Use `export/*-black.svg` or `*-white.svg`. The diagonal gap is a real gap between two shapes, so it survives one colour. On dark backgrounds use the reversed files, not the white export, when colour is available.

## Clear space and minimum size

- Clear space: half the height of the symbol on every side.
- Symbol: 16 px minimum (checked at 16, 20, 24, 32 px). Below that, use the menu bar icon only.
- Horizontal lockup: 120 px wide minimum. Smaller, use the symbol alone.
- Menu bar: 14 px glyph in a 22 pt canvas, template image (macOS recolours it).

## Do not

- Recolour the slid corner with anything but Accent or Accent on dark.
- Close the gap, rotate the diagonal, or change its 45 degree angle.
- Add shadows, outlines or gradients to the symbol. (The app icon uses a subtle background gradient only.)
- Stretch or re-letter the wordmark. Use the supplied paths.
- Put the Ink version on a dark background; it disappears.

## Notes

- The wordmark is drawn as monoline strokes with round caps (`stroke-width` 26 on a 150 unit ascender), not a font, so no font licence applies. Strokes are kept in the master. Expand them in a vector editor if a print vendor requires outlines.
- Trademark clearance has not been checked. Run a professional search before commercial use.
