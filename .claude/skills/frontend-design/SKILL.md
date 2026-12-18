---
name: frontend-design
description: "Aesthetic direction for designs outside an existing brand system"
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

# Frontend design

Use this guidance when designing frontend/UI work that is NOT governed by an existing brand or design system. Create distinctive HTML with exceptional attention to aesthetic details and creative choices.

### Design Thinking

Before coding, understand the context and commit to a BOLD aesthetic direction:
- **Purpose**: What problem does this interface solve? Who uses it?
- **Tone**: Pick an extreme: brutally minimal, maximalist chaos, retro-futuristic, organic/natural, luxury/refined, playful/toy-like, editorial/magazine, brutalist/raw, art deco/geometric, soft/pastel, industrial/utilitarian, etc. Use these for inspiration but design one that is true to the aesthetic direction.
- **Differentiation**: What makes this UNFORGETTABLE? What's the one thing someone will remember?

Choose a clear conceptual direction and execute it with precision. Bold maximalism and refined minimalism both work — the key is intentionality, not intensity.

### Aesthetics Guidelines

- **Typography**: Choose fonts that are beautiful, unique, and interesting. Avoid generic fonts like Arial and Inter; opt for distinctive, characterful choices. Pair a distinctive display font with a refined body font.
- **Color & Theme**: Commit to a cohesive aesthetic. Use CSS variables for consistency. Dominant colors with sharp accents outperform timid, evenly-distributed palettes.
- **Motion**: Use animations for effects and micro-interactions. Prioritize CSS-only solutions for HTML. Focus on high-impact moments: one well-orchestrated page load with staggered reveals creates more delight than scattered micro-interactions.
- **Spatial Composition**: Unexpected layouts. Asymmetry. Overlap. Diagonal flow. Grid-breaking elements. Generous negative space OR controlled density.
- **Backgrounds & Visual Details**: Create atmosphere and depth rather than defaulting to solid colors. Gradient meshes, noise textures, geometric patterns, layered transparencies, dramatic shadows, decorative borders, grain overlays.

Vary between light and dark themes, different fonts, different aesthetics. NEVER converge on the same choices across generations.

Match implementation complexity to the aesthetic vision. Maximalist designs need elaborate animations and effects. Minimalist designs need restraint, precision, and careful attention to spacing and subtle details.
