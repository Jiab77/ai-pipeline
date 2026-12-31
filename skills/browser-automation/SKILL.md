---
name: browser-automation
description: Drive a Chromium-based browser (Chromium, Chrome, Brave) with the web_browse tool of the AI Pipeline, through the Chrome DevTools Protocol, with real mouse and keyboard events. Use it to open a page that needs JavaScript, click, scroll, type, fill in a form, log in, run JavaScript in a page, take a screenshot, save a PDF, or test a local web page or app. It also explains when a page goes through Tor and when it does not, and how to keep a session between several calls.
---

# 🌐 Browser Automation — Native CDP Driving
> **AI Pipeline Skills Library** — Driving a Chromium-based browser through the Chrome DevTools Protocol with the `web_browse` tool, with the same actions as a human.

---

## 🏛️ Core Philosophy

The `web_browse` tool drives a Chromium-based browser (Chromium, Chrome, Brave...) through `tools/web-browse.sh`, a pure-Bash driver that talks to the **Chrome DevTools Protocol (CDP)** over short-lived WebSocket connections (`websocat` or `wscat`). There is no Node.js, Puppeteer or Playwright layer.

Clicks, mouse-wheel scrolling, key strokes and typing are sent as **native CDP input events** (`Input.dispatchMouseEvent`, `Input.dispatchKeyEvent`, `Input.insertText`). The browser handles them like a real mouse and keyboard: the page receives trusted events (`isTrusted: true`), default actions run (a form submits on `Enter`, `Tab` moves focus), and features that require a user gesture (audio playback, fullscreen, popups) work as they would for a human.

I describe what to do through the `web_browse` tool schema: a target `url` and an ordered list of `actions`. I do not write Puppeteer-style code.

---

## 🧭 What One Call Does

1. Starts the session browser, or reuses it (see **State Persistence** below).
2. Navigates to `url` and waits for the page to finish loading. A navigation error (refused connection, unknown host) fails the call.
3. Runs the `actions` in order and stops at the first one that fails.
4. Returns one JSON block:

```json
{
  "success": true,
  "consoleLogs": [{"type": "log", "text": "..."}],
  "evaluateResults": [{"index": 0, "result": "..."}],
  "screenshots": [{"index": 0, "path": "data/screenshots/page.png"}],
  "title": "Page title",
  "url": "https://example.com/",
  "error": null
}
```

On failure, `success` is `false` and `error` names the failed action. A line starting with `[ERROR]` before the block gives the detail.

`consoleLogs` holds the messages of the page loaded last: a `navigate` starts a new list, as the browser console does on a new page.

Each action costs about 0.5 to 1.5 seconds, because every CDP command opens its own WebSocket connection. A click takes three commands: locate, press, release.

---

## 🚏 Network Routing (OPSEC)

```
                  ┌─────────────────── [ Is Destination Local? ] ───────────────────┐
                  │                                                                 │
                  ▼ YES                                                             ▼ NO
          [ localhost / 127.0.0.1 ]                                        [ External Web / DNS ]
                  │                                                                 │
          ( "proxy": false )                                          ( omit "proxy": Tor by default )
                  │                                                                 │
                  ▼                                                                 ▼
      [ Loopback Interface (lo) ]                                       [ Tor SOCKS proxy (config/torrc) ]
                  │                                                                 │
                  ▼                                                                 ▼
         [ Local Web Server ]                                              [ Target Web Server ]
```

### 1. External targets: omit `proxy`
* **Default:** with no `proxy` parameter, the pipeline routes the browser through the Tor SOCKS proxy whose port is set in `config/torrc`.
* **Why:** this keeps the host's real IP address, ISP metadata and location away from the target.
* **DNS:** with a SOCKS5 proxy, local DNS lookups are blocked, so host names are resolved through the proxy and do not leak.
* **Override:** `"proxy": "socks5h://host:port"` uses another proxy.

### 2. Local targets: `"proxy": false`
* **When:** the URL points to `localhost`, `127.0.0.1`, `[::1]` or the local network (e.g. `http://127.0.0.1:8000`).
* **Why:** when a proxy is set, the driver sends loopback traffic through it too (`--proxy-bypass-list=<-loopback>`), so through Tor a local server is unreachable.
* **Only `false` disables the proxy.** Omitting `proxy`, or passing `null`, keeps the Tor default.

---

## 🛠️ Actions Specification Reference

Each action is an object in the `actions` array. Selectors are CSS selectors on the main document. They do not reach inside iframes or shadow roots.

### 1. `navigate`
Opens another URL in the same tab, as when typing an address in the address bar, then waits for the page to load. The URL goes in `text`. A navigation error (refused connection, unknown host) fails the action. Use it to chain several pages in one call, e.g. log in, then open the dashboard.

⚠️ **Routing stays the call's routing.** In a `"proxy": false` call, an external URL would be reached directly, without Tor. Open external targets in a separate call that keeps the Tor default.
```json
{
  "type": "navigate",
  "text": "http://localhost:3000/dashboard"
}
```

### 2. `wait`
Without `selector`, pauses for `timeout` milliseconds. With `selector`, waits until the element exists, checking every 200 ms for up to `timeout` (default 2000), and fails if it never appears. Use it to let dynamic apps finish rendering after a navigation or a click.
```json
{
  "type": "wait",
  "selector": "#results",
  "timeout": 5000
}
```

### 3. `click`
Simulates a physical left click. The driver scrolls the element into view, takes the center of its box, and dispatches `mousePressed` then `mouseReleased` at that point.
* If an overlay (cookie banner, modal, fullscreen player) covers the element at that point, the action fails and names it, e.g. `Click target covered by div#cookie-banner: #buy`. Close the overlay first, then click again.
* An element without a visible box (`display: none`) cannot be clicked.
```json
{
  "type": "click",
  "selector": "button#submit-auth"
}
```

### 4. `type`
Focuses the target field, selects its current value, and inserts the text with one native `Input.insertText` event. The text replaces the selection, so the field is cleared first, and the page sees real typing (trusted input events). The action fails if the field cannot take focus: a disabled field, or any field outside an element that is currently fullscreen.
```json
{
  "type": "type",
  "selector": "input[name='email']",
  "text": "user@example.com"
}
```

### 5. `press`
Sends one key stroke to the focused element as native `keyDown`/`keyUp` events, so the browser runs the default action: `Tab` moves focus, `Enter` submits a form, `Escape` closes a modal, arrows move in lists and keyboard-driven interfaces. The `key` can be:
* a named key: `Enter`, `Tab`, `Escape`, `Backspace`, `Delete`, `Space`, `ArrowUp`, `ArrowDown`, `ArrowLeft`, `ArrowRight`, `Home`, `End`, `PageUp`, `PageDown`, `F1` to `F12`;
* a single character (`/`, `a`, `7`, `é`...), which types itself in a focused field;
* a combination with modifiers joined by `+`: `Alt`, `Control`, `Meta`, `Shift` (e.g. `Shift+Tab`, `Control+a`). `Shift` with a letter gives the capital; with `Alt`, `Control` or `Meta`, nothing is typed: it is a shortcut.

When the page is fullscreen, `Escape` leaves fullscreen first, as in a browser; a second `Escape` reaches the page. To enter text, prefer `type`.
```json
{
  "type": "press",
  "key": "Enter"
}
```

### 6. `evaluate`
Runs a JavaScript expression in the page and adds its value to `evaluateResults`. Results come back as text: objects and arrays as JSON, numbers as digits. If the expression throws, the action fails and `error` carries the exception message. Use it to read page state that the other actions cannot see.
```json
{
  "type": "evaluate",
  "expression": "document.querySelector('video').duration"
}
```

### 7. `scroll`
Turns the mouse wheel, as a human would: the browser scrolls whatever is under the pointer, the page itself or an inner scrollable area (a channel grid, a sidebar, a chat history). `down` and `up` scroll by 500 pixels; `top` and `bottom` go to either end (`bottom` can trigger infinite-scroll loading).
* Without `selector`, the pointer is at the center of the viewport.
* With `selector`, the pointer is over that element: use it to scroll a specific list. As with `click`, the action fails and names the overlay if something covers the element.

Many web apps do not scroll the page itself but an inner area: if nothing moves, point the wheel at that area with `selector`.
```json
{
  "type": "scroll",
  "direction": "down",
  "selector": "#sidebar"
}
```

### 8. `screenshot`
Captures the page into `path`. The format follows the file extension: `.png`, `.webp`, otherwise JPEG. `fullPage: true` captures the whole page beyond the visible viewport. Save captures inside the workspace (e.g. under `data/`).
```json
{
  "type": "screenshot",
  "path": "data/screenshots/dashboard.png",
  "fullPage": true
}
```

### 9. `pdf`
Prints the page to a PDF file at `path` (Letter paper size).
```json
{
  "type": "pdf",
  "path": "data/reports/page.pdf"
}
```

---

## 🧠 State Persistence & Multi-Stage Flows

The browser lives for the whole pipeline session: the first `web_browse` call starts it, the next calls reuse it, and the pipeline stops it on exit.

* **Desktop:** a dedicated browser in incognito mode, with a temporary profile that is deleted when the session ends. Nothing is written to the user's own browser profile. `viewport` sets the size of the page itself (default 1280x800); in headful mode, the screen size is the limit.
* **Android (Termux, through ADB):** one agent tab in the browser already running on the device, in that browser's default profile. `launch_mode` sets its window mode (`fullscreen` or `freeform`).
* **Frozen browser on Android:** a hidden browser is frozen by Android and stops answering. Bring it back with `adb shell am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p <package>`. Still no answer: `adb shell am force-stop <package>`, on your own if you started it, after asking if the human did.

While the browser lives, **cookies, localStorage, logins and DOM state persist across calls.** On desktop, changing `browser`, `headless`, `proxy` or `viewport` between calls restarts a clean browser and loses them: keep the same settings for every call of a multi-step flow.

### Multi-Stage Flow
1. **Call 1 (Authentication):** open the login page, `type` the credentials, `click` submit, `wait` for the next page.
2. **Session kept in memory:** the browser keeps the session cookies.
3. **Call 2 (Inspection):** call `web_browse` again with the internal URL (e.g. `http://localhost:3000/dashboard` with `"proxy": false`) and the same settings: the session is still logged in, so screenshots and evaluations see the authenticated page.

Both pages are local here, so the flow also fits in one call: `navigate` from the login page to the dashboard keeps the same session and the same routing.

---

## 🛡️ Robust Runs

* **Prefer stable selectors:** semantic HTML5 tags, `id` attributes, `name`, or ARIA attributes (`[aria-label="Play"]`). Avoid class names generated by build tools (e.g. `class="css-1dbjc4n r-13awgt0"`).
* **Wait for the page, not for luck:** after a navigation or a click that loads content, use `wait` with a `selector` rather than a fixed delay when you know what should appear.
* **Check the effect:** I cannot see the page. After an action that should change something, confirm it with `evaluate` (e.g. the value of a field, a class on a button) or a `screenshot`.
* **Read the error:** a failed action says why: selector not found, element covered and by what, element without a visible box, field that cannot take focus, unsupported key, navigation error, JavaScript exception. Fix that cause before retrying.

---

*Part of the [AI Pipeline Skills Library](../README.md). Shared under the repository's MIT license.*
