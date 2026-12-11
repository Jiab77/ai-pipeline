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
- PipeWire and a portal backend that allows the requested screen, pointer and keyboard. GNOME and KDE Plasma backends implement RemoteDesktop; wlroots and Hyprland backends do not, and KDE refuses screen casting in X11 sessions.
- An embedded cursor mode is preferred so that captures show the pointer; otherwise the worker falls back to a hidden or metadata cursor and reports `cursor_visible:false`.
- Bash, GJS, Gio/GLib and GStreamer/GstApp introspection.
- GStreamer elements: `pipewiresrc`, `videoconvert`, `videorate`, `pngenc` and `appsink`.
- `stat`, `mkdir`, `chmod`, `mktemp`, `nohup` and other standard utilities. `start` also checks for `jq`.
- Optional: `xkbcli` (libxkbcommon tools; Debian package `libxkbcommon-tools`) for layout-correct text input, see [Keyboard layout](#keyboard-layout). Without it, text uses keysyms as before.
- On Debian, a KDE session needs `kwin-common` (KWin's screencast plugin) and `qt6-wayland` (Wayland platform plugin for the KDE portal); both are dropped by `--no-install-recommends`.

The current shell implementation uses GNU-style `stat` options. A compatible portal is required; the presence of GJS or PipeWire alone is not enough. If a dependency is missing, install it separately; the plugin does not install packages.

Packages for the GJS worker, the GStreamer elements and `xkbcli`:

```bash
# Debian / Ubuntu
sudo apt install gjs gir1.2-gstreamer-1.0 gir1.2-gst-plugins-base-1.0 gstreamer1.0-pipewire \
  gstreamer1.0-plugins-base gstreamer1.0-plugins-good libxkbcommon-tools

# Arch Linux (xkbcli ships with libxkbcommon)
sudo pacman -S gjs gst-plugins-base gst-plugins-good gst-plugin-pipewire libxkbcommon
```

Then run `desktop.sh doctor` to check that the elements and the portal are found.

```bash
./plugins/desktop/desktop.sh doctor
./plugins/desktop/desktop.sh selftest
```

`doctor` checks the GStreamer elements and selected GJS introspection features, then reads the portal's RemoteDesktop and ScreenCast properties (versions, device and source types, cursor modes) without opening a dialog or a session. It fails when the backend lacks RemoteDesktop or ScreenCast, keyboard and pointer devices, or a monitor source. It does **not** prove that a portal session can be opened. `selftest` runs 31 validation cases (input requests and keyboard tables); it does **not** test the desktop. Both report `desktop_tested:false`.

## Validation and limitations

Session 2026-12-06: GNOME/Wayland (host) and KDE Plasma (KWin 6.3.6, virtual output, in a disposable Debian trixie VM running in the browser through unkernel). On both, all 94 printable ASCII characters were typed correctly with the `us` and `ch fr` layouts in keycode mode, and capture and pointer input worked on KDE. In that VM, xdg-desktop-portal 1.20.3 refused every input call ("Invalid session") unless it ran under `gdb`; the cause is not established and may come from the emulated environment. The KDE results above were therefore obtained with the frontend under `gdb`, and with KWin's restricted-protocol checks disabled (no Plasma session in the VM); a validation on a real KDE system is still required.

The original prototype was tested on GNOME/Wayland with a GTK test surface, GIMP, Wireshark and Blender under explicit user consent. The relocated plugin and dedicated pipeline tools were also exercised in a GNOME/Wayland session, including capture and interaction with GIMP and Wireshark. These tests do not validate every action, backend or failure path.

Other portal backends, a real (non-emulated) KDE session, fractional scaling, multi-monitor arrangements, display changes, lock/suspend, layouts other than `us` and `ch fr`, multi-layout configurations, Unicode beyond the keyboard table, relative motion and scroll are not fully validated. Refusal, revocation or interruption during input, crash recovery, concurrent startup, socket backpressure and cleanup also need focused testing. No compatibility claim is made for macOS, Windows, Android or X11 by this backend.

The interactive test scripts live separately in the development prototype, not in this plugin. Their previous test runner has been syntax-checked but has not itself been run end-to-end, and it targets the prototype layout rather than this relocated plugin.

## Start and stop a session

Run the following from the project root:

```bash
./plugins/desktop/desktop.sh start
./plugins/desktop/desktop.sh status
```

`start` checks dependencies, starts a worker and returns once its local socket responds. Its output can include the `doctor` JSON followed by the worker status; do not assume a single JSON object for this command. The initial status can be `starting` or already `ready`. When prompted, the user must explicitly approve the portal request. The worker reports `ready` only after obtaining a real frame; do not send input before then. Check `status` again if necessary.

A refused portal request or startup failure triggers worker cleanup; inspect `logs` for details. Cleanup under all failure conditions has not been exhaustively tested. An existing responding session is reported rather than silently replaced. If startup reports that a previous socket or PID is unsafe, or a start lock exists, the plugin refuses to launch another session; it does not automatically remove the lock or kill the previous PID.

When finished:

```bash
./plugins/desktop/desktop.sh stop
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
| `text` | `text` | 1–200 Unicode code points; ASCII controls (U+0000–U+001F and U+007F) and unpaired surrogates are rejected. Typed as keycodes of the real layout when a keyboard table exists, otherwise as keysyms; see [Keyboard layout](#keyboard-layout). |
| `stroke` | `points` | Array of 2–200 `[x, y]` pairs. All coordinates are validated before pressing the left button. |
| `scroll` | `axis`, `steps` | Axis 0 or 1; nonzero integer steps between −20 and 20. |

Example requests, **only after the session is ready and the correct target is visible**:

```bash
printf '%s\n' '{"op":"capture"}' | ./plugins/desktop/desktop.sh send
printf '%s\n' '{"op":"move","x":400,"y":300}' | ./plugins/desktop/desktop.sh send
printf '%s\n' '{"op":"click"}' | ./plugins/desktop/desktop.sh send
printf '%s\n' '{"op":"chord","keys":[65507,110]}' | ./plugins/desktop/desktop.sh send
printf '%s\n' '{"op":"text","text":"Test"}' | ./plugins/desktop/desktop.sh send
printf '%s\n' '{"op":"stroke","points":[[400,300],[430,330],[460,300]]}' | ./plugins/desktop/desktop.sh send
```

For pointer actions, coordinates belong to the selected stream's **logical** coordinate space, not necessarily to screenshot pixels. `status` exposes `logical_size` and `frame_size`; they matched in the tested GNOME session, but scaling and multi-monitor handling remain unvalidated. `logical_source` tells where the logical size came from: the stream's `logical_size`, else its `size`, else `frame` (the first frame's pixel size, which is wrong under fractional scaling). `cursor_visible` is false when the backend offers no embedded cursor. Do not reuse example coordinates without checking the actual screen.

A successful input response means the backend calls completed, **not** that the intended UI effect occurred. Observe, act, and verify the result. The worker rejects concurrent action requests as busy rather than queueing them; `status` and `stop` can still be requested. It does not expose independent press/release operations. If a client times out or the connection closes, the input outcome can be unknown: do not automatically replay the action. Request IDs and deduplication are not implemented.

## Keyboard layout

The portal's keysym injection (`NotifyKeyboardKeysym`) lets the compositor choose the key. With some layouts it picks a hidden duplicate and presses it without that level's modifiers: with `ch fr`, `<`, `>` and `$` came out as `y`, `x` and `4` on both GNOME and KDE. It also cannot produce dead-key characters such as `^`, `` ` `` and `~`, which were lost.

At `start`, `desktop.sh` therefore builds a table (`keymap.json` in the run directory) for printable ASCII, printable Latin-1 and `€`:

- Layout source, first match wins: `DESKTOP_XKB_LAYOUT`, `DESKTOP_XKB_VARIANT`, `DESKTOP_XKB_OPTIONS` and `DESKTOP_XKB_MODEL`; else the first xkb input source of GNOME (`gsettings`); else the first layout of KDE's `kxkbrc`. No layout is assumed.
- `xkbcli how-to-type` gives, for each character, the key and level of that layout. The lowest level with the fewest modifiers wins; model-dependent keys (`LSGT`, present on 105-key keyboards only, and extended evdev keys such as `KEY_DOLLAR`) are used only when no other key exists. The Shift and level-3 (AltGr) keys are read from the layout too.
- A dead-key character is typed as its dead key followed by Space.
- The worker validates the table, then types each listed character with `NotifyKeyboardKeycode`, pressing Shift and/or level 3 around the key. Characters outside the table keep the keysym path.
- Without `xkbcli`, an unknown layout, invalid settings or an empty table, `keymap.json` records the reason and text uses keysyms as before. `status` reports `keyboard`: `mode` (`keycode` or `keysym`), the layout source, layout and variant, the character count, or the reason.

Limits: only the first configured layout is used, so with several layouts the active one must be the first, or be set through `DESKTOP_XKB_*`. An active Caps Lock inverts letter case in keycode mode. `chord` keeps XKB keysyms. Building the table takes about 1.6 seconds on the tested host.

## Runtime, privacy and security

- The runtime is `data/desktop/`: `current` identifies the latest run, `start.lock` serializes startup, and each `run.*` directory contains a PID file, socket, lifecycle log and `captures/` directory.
- The runtime is checked for ownership and mode `700`; the script uses `umask 077`. The local Unix socket is not a network listener. This is not a security boundary against other processes running as the same user.
- PipeWire frames are processed in memory at up to 2 frames per second. An explicit `capture` writes a PNG to the run's private capture directory. The plugin does not itself upload captures.
- Captures and run logs are retained locally; there is currently no automatic retention or deletion policy. They can contain sensitive desktop information.
- The worker's lifecycle log records operation names, not typed text or screenshot content. Other invoking layers may log their own arguments. Sending a capture to a vision model transmits that image to the model provider; pipeline media auto-detection can also ingest returned image paths when enabled.
- The worker is bounded to 30 minutes total by default, 10 minutes without requests and 90 seconds for startup. The total lifetime is set in minutes with `start --lifetime MIN` or the `DESKTOP_LIFETIME` environment variable (the option wins); `0` removes the lifetime limit, while the idle and startup limits still apply. `status` reports `lifetime_min` and `lifetime_remaining_s` (`null` without a lifetime limit). Portal requests also have their own timeout. These are implemented safeguards, not guarantees against every failure.
- The worker requests one monitor stream, keyboard and pointer, and an embedded cursor when the backend offers one. It has no window-listing or window-management API. Mouse gestures and keyboard shortcuts operate on the visible desktop instead.

## References

- [XDG Desktop Portal: RemoteDesktop](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.RemoteDesktop.html)
- [XDG Desktop Portal: ScreenCast](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.ScreenCast.html)
