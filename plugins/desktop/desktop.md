# Desktop plugin

An optional Linux desktop-control plugin for interactive Wayland sessions. It combines screen capture and pointer/keyboard input through the XDG Desktop Portal. The user grants access through the portal dialog; a session-scoped worker keeps that access alive across commands.

The plugin is available as a standalone CLI and through the five dedicated `desktop_*` pipeline tools. The implementation and its limitations are documented below; it should not be treated as production-hardened.

## Components

- `desktop.sh` — Bash entry point: dependency checks, session lifecycle and JSON client.
- `worker.js` — GJS worker: portal session, PipeWire capture, input events and local socket.
- `data/desktop/` — private runtime created as needed; not part of the plugin source.

The worker runs in the background only for the bounded session. It keeps one D-Bus connection, portal session and PipeWire file descriptor across separate CLI calls. The plugin does not install a service, start automatically, request root privileges, or store portal permission tokens. Node.js and Python are not needed at runtime.

## Requirements

- Linux with an interactive graphical session and an XDG portal backend exposing both **RemoteDesktop** and **ScreenCast**.
- PipeWire and a portal backend that allows the requested screen, pointer, keyboard and embedded cursor mode.
- Bash, GJS, Gio/GLib and GStreamer/GstApp introspection.
- GStreamer elements: `pipewiresrc`, `videoconvert`, `videorate`, `pngenc` and `appsink`.
- `stat`, `mkdir`, `chmod`, `mktemp`, `nohup` and other standard utilities. `start` also checks for `jq`.

The current shell implementation uses GNU-style `stat` options. A compatible portal is required; the presence of GJS or PipeWire alone is not enough. If a dependency is missing, install it separately; the plugin does not install packages.

```bash
bash plugins/desktop/desktop.sh doctor
bash plugins/desktop/desktop.sh selftest
```

`doctor` checks the GStreamer elements and selected GJS introspection features; it does **not** prove that a portal session can be opened. `selftest` runs 23 input-validation cases; it does **not** test the desktop. Both report `desktop_tested:false`.

## Validation and limitations

The original prototype was tested on GNOME/Wayland with a GTK test surface, GIMP, Wireshark and Blender under explicit user consent. The relocated plugin and dedicated pipeline tools were also exercised in a GNOME/Wayland session, including capture and interaction with GIMP and Wireshark. These tests do not validate every action, backend or failure path.

KDE and other portal backends, fractional scaling, multi-monitor arrangements, display changes, lock/suspend, all keyboard layouts, Unicode input, relative motion and scroll are not fully validated. Refusal, revocation or interruption during input, crash recovery, concurrent startup, socket backpressure and cleanup also need focused testing. No compatibility claim is made for macOS, Windows, Android or X11 by this backend.

The interactive test scripts live separately in the development prototype, not in this plugin. Their previous test runner has been syntax-checked but has not itself been run end-to-end, and it targets the prototype layout rather than this relocated plugin.

## Start and stop a session

Run the following from the project root:

```bash
bash plugins/desktop/desktop.sh start
bash plugins/desktop/desktop.sh status
```

`start` checks dependencies, starts a worker and returns once its local socket responds. Its output can include the `doctor` JSON followed by the worker status; do not assume a single JSON object for this command. The initial status can be `starting` or already `ready`. When prompted, the user must explicitly approve the portal request. The worker reports `ready` only after obtaining a real frame; do not send input before then. Check `status` again if necessary.

A refused portal request or startup failure triggers worker cleanup; inspect `logs` for details. Cleanup under all failure conditions has not been exhaustively tested. An existing responding session is reported rather than silently replaced. If startup reports that a previous socket or PID is unsafe, or a start lock exists, the plugin refuses to launch another session; it does not automatically remove the lock or kill the previous PID.

When finished:

```bash
bash plugins/desktop/desktop.sh stop
```

The response `{"ok":true,"stopping":true}` acknowledges the stop request; it is not by itself proof that the worker and portal session have finished closing. Check the lifecycle log and, when necessary, verify that the corresponding worker has exited and its socket is gone. The worker also attempts cleanup on portal revocation, SIGINT/SIGTERM, stream failure and its deadlines; these failure paths are not exhaustively tested.

**Do not issue input blindly:** it goes to the current desktop focus or pointer position, which might be a terminal or a different application. Confirm the intended target before acting.

## Commands

| Command | Purpose |
|---|---|
| `doctor` | Check selected runtime dependencies without interacting with the desktop. |
| `selftest` | Run input-validation tests without interacting with the desktop. |
| `start` | Start or report a session; the user approves access through the portal. |
| `status` | Query the existing worker; never starts a session. |
| `send` | Read one JSON request from stdin and return the worker response. |
| `stop` | Request session shutdown. |
| `logs` | Print the current run's lifecycle log. |

For `start`, `status`, `send`, `stop` and `logs`, the shell checks the private runtime directory and creates it if missing. Thus `status` does not launch a session, but can create `data/desktop/` on first use.

## JSON input protocol

`send` accepts one JSON object on a single input line. The worker responds with a JSON object containing `ok` and either the operation result or an error. Unsupported fields and invalid values are rejected.

| Operation | Fields | Meaning and limits |
|---|---|---|
| `status` | none | Report worker state and stream metadata. |
| `stop` | none | Request shutdown. |
| `capture` | none | Save a fresh frame as a PNG and return its path and dimensions. |
| `move` | `x`, `y` | Absolute non-negative logical coordinates, bounded by the selected stream. |
| `relative` | `dx`, `dy` | Finite pointer deltas, each within −4096 to 4096. |
| `click` | `button` optional | Evdev button 272, 273 or 274; defaults to 272. |
| `chord` | `keys` | Array of 1–8 distinct integer XKB keysyms, pressed in order and released in reverse. |
| `text` | `text` | 1–200 Unicode code points; ASCII controls (U+0000–U+001F and U+007F) and unpaired surrogates are rejected. Actual application and layout support must be tested. |
| `stroke` | `points` | Array of 2–200 `[x, y]` pairs. All coordinates are validated before pressing the left button. |
| `scroll` | `axis`, `steps` | Axis 0 or 1; nonzero integer steps between −20 and 20. |

Example requests, **only after the session is ready and the correct target is visible**:

```bash
printf '%s\n' '{"op":"capture"}' | bash plugins/desktop/desktop.sh send
printf '%s\n' '{"op":"move","x":400,"y":300}' | bash plugins/desktop/desktop.sh send
printf '%s\n' '{"op":"click"}' | bash plugins/desktop/desktop.sh send
printf '%s\n' '{"op":"chord","keys":[65507,110]}' | bash plugins/desktop/desktop.sh send
printf '%s\n' '{"op":"text","text":"Test"}' | bash plugins/desktop/desktop.sh send
printf '%s\n' '{"op":"stroke","points":[[400,300],[430,330],[460,300]]}' | bash plugins/desktop/desktop.sh send
```

For pointer actions, coordinates belong to the selected stream's **logical** coordinate space, not necessarily to screenshot pixels. `status` exposes `logical_size` and `frame_size`; they matched in the tested GNOME session, but scaling and multi-monitor handling remain unvalidated. Do not reuse example coordinates without checking the actual screen.

A successful input response means the backend calls completed, **not** that the intended UI effect occurred. Observe, act, and verify the result. The worker rejects concurrent action requests as busy rather than queueing them; `status` and `stop` can still be requested. It does not expose independent press/release operations. If a client times out or the connection closes, the input outcome can be unknown: do not automatically replay the action. Request IDs and deduplication are not implemented.

## Runtime, privacy and security

- The runtime is `data/desktop/`: `current` identifies the latest run, `start.lock` serializes startup, and each `run.*` directory contains a PID file, socket, lifecycle log and `captures/` directory.
- The runtime is checked for ownership and mode `700`; the script uses `umask 077`. The local Unix socket is not a network listener. This is not a security boundary against other processes running as the same user.
- PipeWire frames are processed in memory at up to 2 frames per second. An explicit `capture` writes a PNG to the run's private capture directory. The plugin does not itself upload captures.
- Captures and run logs are retained locally; there is currently no automatic retention or deletion policy. They can contain sensitive desktop information.
- The worker's lifecycle log records operation names, not typed text or screenshot content. Other invoking layers may log their own arguments. Sending a capture to a vision model transmits that image to the model provider; pipeline media auto-detection can also ingest returned image paths when enabled.
- The worker is bounded to 30 minutes total, 10 minutes without requests and 90 seconds for startup. Portal requests also have their own timeout. These are implemented safeguards, not guarantees against every failure.
- The worker requests one monitor stream, keyboard and pointer, and an embedded cursor. It has no window-listing or window-management API. Mouse gestures and keyboard shortcuts operate on the visible desktop instead.

## References

- [XDG Desktop Portal: RemoteDesktop](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.RemoteDesktop.html)
- [XDG Desktop Portal: ScreenCast](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.ScreenCast.html)
