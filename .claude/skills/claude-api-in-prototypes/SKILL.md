---
name: claude-api-in-prototypes
description: "Call Claude from your HTML artifacts via window.claude.complete"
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

# Claude API in prototypes

Your HTML artifacts can call Claude via a built-in helper. No SDK or API key needed.

```html
<script>
(async () => {
  const text = await window.claude.complete("Summarize this: ...");
  // or with a messages array:
  const text2 = await window.claude.complete({
    messages: [{ role: 'user', content: '...' }],
  });
})();
</script>
```

Calls default to `claude-haiku-4-5` with a 1024-token output cap. The body may also set `model` (haiku/sonnet families only), `max_tokens` (up to 32000), `system`, `tool_choice`, and client `tools` — standard Messages API shapes, except each tool also carries `run: async (input) => string` and the helper executes tool calls in-page and loops (max 8 model calls), resolving with the final text. Handler throws become is_error tool_results. Server tools (web search etc.) are rejected; no streaming; rate-limited 15 calls/minute per user, loop iterations included. Shared artifacts run under the viewer's quota.
