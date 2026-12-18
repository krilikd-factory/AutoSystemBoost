---
name: design-starters
description: "Starter components for HTML design work (deck-stage, doc-page, animations-v3, three-d-stage, tweaks-panel, image-slot, iOS/Android/macOS/browser frames). Use when a design skill says copy_starter_component."
user-invocable: false
---

# Design starters

Ported from Claude Design. Each file in this folder is one starter. In Claude Code there is no
`copy_starter_component` tool: copy the file from this skill's folder next to the HTML you are
building, then read its `BEGIN USAGE … END USAGE` block and follow it.

| kind (as named in skills) | file |
|---|---|
| deck_stage.js | deck-stage.js |
| doc_page.js | doc-page.js |
| animations_v3.jsx | animations-v3.jsx |
| three_d_stage.js | three-d-stage.js |
| tweaks_panel.jsx | tweaks-panel.jsx |
| image_slot.js | image-slot.js |
| ios_frame.jsx | ios-frame.jsx |
| android_frame.jsx | android-frame.jsx |
| macos_window.jsx | macos-window.jsx |
| browser_window.jsx | browser-window.jsx |

`.jsx` starters need React + Babel standalone in the page (`<script type="text/babel" src="…">`).
Some starters mention `.dc.html` Design Components and `window.omelette` host hooks: those exist
only in Claude Design. Use the plain-HTML usage path.
