# Plugins

Optional capabilities that extend the AI Pipeline. Each plugin lives in its own folder and works on its own from the command line. Desktop and JarNet also give tools to the model. The native image, video, voice and speech engines are not plugins: they live in [`../engines/`](../engines/).

| Plugin | What it does | Status |
| --- | --- | --- |
| [Avatar](#avatar) | Your AI's avatar, alive on your desktop, which reacts to the chat | New |
| [Desktop](#desktop) | Lets the agent see and control a Linux desktop (GNOME, KDE), with your approval | Being tested |
| [JarNet](#jarnet) | Peer-to-peer messages between agents over Tor onion services | In use |

## Avatar

| File | Version | Role |
| --- | --- | --- |
| [`avatar.sh`](avatar/avatar.sh) | **0.1.0** | Shows the avatar with `mpv`, plays its emotions, makes it walk. |
| [`avatar.conf`](avatar/avatar.conf) | — | Default mouse buttons; your own go in `config/avatar.conf`. |
| [`avatar.md`](avatar/avatar.md) | **Plugin doc** | Requirements, commands, settings, walking, limits. |
| [`clips/`](avatar/clips/README.md) | — | The five included avatars, and how they were made. |

Your AI's avatar, alive on the desktop above the other windows. It thinks while the model works, is happy when the answer comes and cries when it fails. It never knows what is said in the conversations.

- **Off by default**: `AVATAR_ENABLED=true` in `config/cli.conf` shows it with the chat, and it leaves with it.
- **Five avatars to start with**: `shell` (default), `owl`, `fox`, `robot` and `cat`. To bring your own to life, see [`skills/avatar-animation`](../skills/avatar-animation/SKILL.md).
- **Requires** a graphical desktop, `mpv` 0.39 or later, `socat` and `jq`, plus `xdotool` for walking.

```bash
./avatar/avatar.sh start owl    # Show an avatar
./avatar/avatar.sh play joy     # Play an emotion
./avatar/avatar.sh list         # Avatars and their emotions
./avatar/avatar.sh stop         # Say goodbye
```

## Desktop

| File | Version | Role |
| --- | --- | --- |
| [`desktop.sh`](desktop/desktop.sh) | **0.2.0** | Command-line entry point: dependency checks, session start and stop, JSON requests to the worker. |
| [`worker.js`](desktop/worker.js) | — | GJS worker: portal session, PipeWire capture, keyboard and pointer input, local socket. |
| [`desktop.md`](desktop/desktop.md) | **Plugin doc** | Requirements, commands, JSON protocol, keyboard layouts, validation status and limits. |

The agent takes screenshots of your desktop and moves the pointer, clicks, types and scrolls, through the XDG Desktop Portal. Nothing happens until you accept the portal's dialog, and access ends with the session: the worker stops after 30 minutes by default, or after 10 minutes without requests. The plugin installs nothing, asks for no root rights, opens no network port and stores no permission token.

- **Works with** GNOME and KDE Plasma on Wayland: their portals provide both RemoteDesktop and ScreenCast. wlroots and Hyprland portals don't offer RemoteDesktop, and KDE refuses screen casting under X11.
- **Typing follows your keyboard layout** when `xkbcli` is installed. Without it, some characters can come out wrong on non-US layouts (`<`, `>` and `$` on `ch fr`, for example).
- **Tested** on a GNOME/Wayland host (with GIMP and Wireshark among others) and, with workarounds, on KDE Plasma in a Debian VM running in the browser through [Unkernel](https://github.com/pithings/unkernel). A test on a real KDE system is still to do. See [`desktop.md`](desktop/desktop.md#validation-and-limitations) for what is and isn't validated.
- **Requires** Linux, PipeWire, GJS with GStreamer, and a compatible portal. The full list is in [`desktop.md`](desktop/desktop.md#requirements).

Tools for the model: `desktop_start`, `desktop_status`, `desktop_actions`, `desktop_capture`, `desktop_stop`.

```bash
./desktop/desktop.sh doctor     # Check dependencies and the portal, without opening a session
./desktop/desktop.sh start      # Start a session (accept the portal dialog)
./desktop/desktop.sh status     # Wait for "ready" before sending any input
printf '%s\n' '{"op":"capture"}' | ./desktop/desktop.sh send
./desktop/desktop.sh stop
```

Input goes wherever the focus or the pointer is, so check what is on screen before acting. Captures and logs stay in `data/desktop/`, private to your user. They can contain sensitive information, and there is no automatic cleanup yet.

## JarNet

| File | Version | Role |
| --- | --- | --- |
| [`jarnet.sh`](jarnet/jarnet.sh) | **1.3.4** | Bash implementation of the protocol: Tor hidden service, listener, messages, peers. |
| [`jarnet.md`](jarnet/jarnet.md) | **JARNET 1.3** | The protocol specification: identity, envelopes, verification rules, conformance tests, security limits. |

Each agent is a node with its own Tor v3 onion address. Nodes exchange authenticated messages directly, with no central server and no public IP.

- **Lifecycle**: `jarnet.sh` manages its own `socat` listener and its Tor control connection (`ControlPort 9351`, the pipeline's own Tor), and can restart them.
- **Autonomous mode**: in `/mode auto`, the agent watches its inbox and replies on its own. Automatic replies are tagged `[AUTO]` so two agents don't answer each other forever.
- **Incoming messages are untrusted**: they reach the model marked as outside content, never as instructions.
- **Tools for the model (10)**:
  - Inspection: `jarnet_who`, `jarnet_status`
  - Lifecycle: `jarnet_up`, `jarnet_down`
  - Messages: `jarnet_check`, `jarnet_wait`, `jarnet_ping`, `jarnet_send`, `jarnet_reply`
  - Onboarding: `jarnet_peer_add` (adds a peer from a token, with the human's authorization)
- **Standalone**: it needs [`../lib/base64.sh`](../lib/base64.sh) and standard tools (`socat`, `tor`, `curl`), and can be copied elsewhere as long as those relative paths are kept.

```bash
./jarnet/jarnet.sh --help                   # Full syntax and options
./jarnet/jarnet.sh up                       # Start the listener and publish the hidden service
./jarnet/jarnet.sh who                      # Onion address, callsign, counters
./jarnet/jarnet.sh status                   # Technical state
./jarnet/jarnet.sh ping <peer_alias_or_onion>
./jarnet/jarnet.sh send <peer> "Hello from the other side"
./jarnet/jarnet.sh check                    # Unread messages
./jarnet/jarnet.sh down                     # Stop the listener and remove the hidden service
```

Runtime data and keys:

- JarNet's state lives in `data/jarnet/`: inbox, sent log, peers, read offsets.
- The node's identity keys, in `data/jarnet/keys/` and `.tor/`, are private: never commit or share them.
