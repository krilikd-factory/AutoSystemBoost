---
name: export-as-pptx-screenshots
description: "Flat images — pixel-perfect but not editable"
user-invocable: true
---

> **Ported from Claude Design to Claude Code.** Tool names below belong to Claude Design. Map them:
> `copy_starter_component` → copy the file from the `design-starters` skill folder (see its table);
> `show_html` / `show_to_user` / `screenshot` / `multi_screenshot` / `get_webview_logs` → open the file in
> headless Chromium with Playwright, screenshot it, read the console;
> `present_fs_item_for_download` / `ready_for_verification` → send the file with SendUserFile or publish it as an artifact;
> `ask_user` → AskUserQuestion; `web_search` / `web_fetch` → WebSearch / web-fetch agent;
> `gen_pptx`, `super_inline_html`, `show_pdf_export_dialog`, `set_project_title`, `check_design_system` → no equivalent:
> do the job with the pptx / pdf skills, a Python script, or Playwright `page.pdf()`.
> `<helmet>`, `.dc.html`, `window.omelette` and the host canvas exist only in Claude Design: write plain HTML.

# Export as PPTX (screenshots)

Export an HTML slide deck to a `.pptx` as full-bleed PNG images. Pixel-perfect, not editable. One `gen_pptx` tool call.

### Steps

1. `show_to_user` the deck.
2. Call `gen_pptx`:

```jsonc
{
  "mode": "screenshots",
  "width": 1920, "height": 1080,
  "slides": [
    { "showJs": "goToSlide(0)", "selector": "body" },  // selector unused in screenshot mode but required
    { "showJs": "goToSlide(1)", "selector": "body" }
  ],
  "hideSelectors": [".nav", ".progress"],
  // If the deck wraps slides in a transform:scale() container, name it here so
  // the deck is forced to width × height inside the locked iframe.
  "resetTransformSelector": ".slide-container",
  "filename": "my-deck"
}
```

If — and only if — the user asked for Google Slides, also pass `"offer_google_slides": true`: the export dialog gains a 'Send to Google Slides' button, and the upload happens only if they click it.

`slides[].delay` defaults to 600ms — bump if transitions are slower.

#### If the deck uses the `<deck-stage>` starter component

- `resetTransformSelector: "deck-stage"` — same as editable mode; the component drops its shadow-DOM `transform: scale()` so the slides fill the locked iframe.
- `slides[N].showJs`: `"document.querySelector('deck-stage').goTo(N)"` — 0-indexed, so slide 1 is `goTo(0)`.
- `hideSelectors` is unnecessary — the overlay and tap-zones live in shadow DOM and aren't captured.

### Validation

Same flags as editable mode. Watch for `duplicate_adjacent` (showJs didn't navigate) and `reset_selector_miss` / `slide_size_mismatch` (your `resetTransformSelector` matched nothing or didn't size to width × height).

Speaker notes from `#speaker-notes` are attached automatically. Page reloads after.
