---
name: make-tweakable
description: "Add in-design tweak controls"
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

# Make tweakable

Make sure your design supports Tweaks. If the user tells you what to make tweakable, do that. If not, pick a few high-impact values — key colors, a layout variant, a feature flag, headline copy. Keep the Tweaks panel small and tasteful; hide it completely when Tweaks is off.
