---
name: interactive-prototype
description: "Working app with real interactions"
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

# Interactive prototype

Create a fully interactive prototype with realistic state management and transitions. Use React useState/useEffect for dynamic behavior. Include hover states, click interactions, form validation, animated transitions, and multi-step navigation flows. It should feel like a real working app, not a static mockup.
