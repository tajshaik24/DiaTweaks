---
name: dia-browser
description: Read and drive the user's Dia browser tabs from the command line with `diatweaks browser`. Use when asked to look at, open, read, navigate or run JavaScript in a page in Dia.
---

# Controlling Dia with `diatweaks browser`

`diatweaks browser` lists, opens, reads and scripts the tabs in the user's Dia. Always add `--json` and read the result as JSON.

## Before you start

The user has to turn on "Let Command-Line Tools Control Dia" in Dia → Settings → Patches (under App), or run `diatweaks enable commandLineControl`. Until then every command fails with code `disabled` and exit status 4. `read` and `eval` also need Dia to have been started with `--enable-applescript-javascript`; otherwise they fail with `javascript_disabled`. Tell the user to quit Dia and run `open -a Dia --args --enable-applescript-javascript`. The other commands don't need it.

The first time a tool controls Dia, macOS asks whether the terminal app may control Dia; the user has to allow it.

Don't turn the setting on yourself. Tell the user what to switch on.

## Commands

All take `--json`. Tab and window ids are strings from `tabs`; don't guess them.

- `diatweaks browser tabs --json` lists every tab in every window.
- `diatweaks browser open <url> [--window <id>] --json` opens a new tab.
- `diatweaks browser goto <url> [--tab <id>] --json` loads a URL in a tab (the active tab by default).
- `diatweaks browser focus <tab> --json` brings a tab to the front.
- `diatweaks browser close <tab> --json` closes a tab.
- `diatweaks browser wait [--tab <id>] [--timeout <seconds>] --json` returns when the tab has stopped loading.
- `diatweaks browser read [--tab <id>] [--max <chars>] --json` returns the page's title, URL and visible text.
- `diatweaks browser eval '<javascript>' [--tab <id>] --json` runs JavaScript in the page and returns the result.

## Output

Success prints one JSON object on stdout and exits 0.

- `tabs`: `{"tabs": [{"window", "id", "title", "url", "loading", "pinned", "focused", "profile"}]}`
- `open`, `goto`, `focus`: `{"tab": {...}}`, a tab object as above
- `close`: `{"closed": "<tab id>"}`
- `wait`: `{"tab": {...}, "waited": <seconds>}`
- `read`: `{"tab": {...}, "text": "...", "truncated": <bool>}`
- `eval`: `{"tab": "<tab id>", "result": <JSON value>}`, the JavaScript result as JSON (a string stays a string; `undefined` and a thrown error both come back as `null`)

Failure prints `{"error": {"code": "...", "message": "..."}}` and exits non-zero. Codes: `disabled` (4), `timeout` (3, from `wait`), `automation_denied` and `sandboxed` (5), `not_running`, `no_such_tab`, `no_window`, `javascript_disabled`, `usage`, `failed` (1 each).

## How to work

1. Run `tabs` to see what is open. Don't change tabs the user didn't mention; open your own with `open` and close it when you are done.
2. After `open` or `goto`, run `wait` before `read`.
3. `read` returns plain text, cut at 20000 characters by default (`truncated` says so). Raise `--max` or use `eval` to pull out only what you need, such as `document.querySelector('h1').textContent`.
4. `eval` runs in the page with the user's logins. Don't submit forms, post, buy or delete unless the user asked for exactly that.
5. Pass JavaScript and URLs as single quoted arguments; nothing else needs escaping.

## If it fails

- `disabled`: ask the user to turn on "Let Command-Line Tools Control Dia" in Dia → Settings → Patches (under App).
- `automation_denied`: ask the user to allow their terminal app under System Settings > Privacy & Security > Automation.
- `sandboxed`: this process can't send commands to Dia. Run it outside the sandbox.
- `javascript_disabled`: ask the user to quit Dia and start it with `open -a Dia --args --enable-applescript-javascript`.
- `not_running`: ask the user to open Dia.
