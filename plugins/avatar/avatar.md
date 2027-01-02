# Avatar plugin

Your AI's avatar, alive on the desktop, above the other windows, without frame or background. It breathes, plays an emotion now and then, reacts to the mouse and, if you want, follows it.

An AI of the pipeline can already draw its own portrait (`create_avatar`). This plugin shows the same being in motion. Five avatars are included, for an AI that has no clips of its own yet; [`skills/avatar-animation`](../../skills/avatar-animation/SKILL.md) explains how to make them.

The plugin only plays ready-made clips with `mpv`: no installation, no network, no autostart. The pipeline tells it when to think, rejoice or cry, never what is said in the conversations.

## Requirements

- A graphical desktop. On Linux the window goes through X11 (XWayland under Wayland) when it is there, because a Wayland window can neither place itself nor stay on top. Without X11 it uses Wayland: you place the avatar with the mouse, other windows can cover it, and it does not walk.
- `mpv` 0.39 or later, built with the `libvpx-vp9` decoder, the one that keeps the transparency.
- `socat` and `jq`, already used by the pipeline.
- `xdotool`, only for walking (Linux, with X11).

```bash
# Debian / Ubuntu
sudo apt install mpv socat jq xdotool

# Arch Linux
sudo pacman -S mpv socat jq xdotool
```

## Commands

```bash
./avatar.sh start            # Show the default avatar
./avatar.sh start owl        # Show another one
./avatar.sh start --walk     # Same, and it follows the mouse when you brush it
./avatar.sh play cry         # Play an emotion, then go back to idle
./avatar.sh list             # Available avatars and their emotions
./avatar.sh stop             # Say goodbye
```

| Mouse | Effect |
| --- | --- |
| Drag | Moves the avatar |
| Double click | Joy |
| Double right click | Closes it |

To change them, create `config/avatar.conf` with only the lines you want to change. It is loaded over the default [`avatar.conf`](avatar.conf), and updates leave it alone:

```text
MBTN_LEFT_DBL  run bash "${working-directory}/avatar.sh" play yawn
MBTN_RIGHT_DBL ignore
```

| Variable | Meaning |
| --- | --- |
| `AVATAR_ENABLED` | `true`: starts with the chat (`false`) |
| `AVATAR_NAME` | Default avatar (`shell`) |
| `AVATAR_SIZE` | Height on screen in pixels (`420`, the size of the clips) |
| `AVATAR_WALK` | `true`: always start with `--walk` (`false`, but `true` when started by the chat) |

> [!NOTE]
> Set these variables in `config/cli.conf` file.

Any script can call `play`, for example to know from afar how a long command ended:

```bash
./build.sh && ./avatar.sh play joy || ./avatar.sh play cry
```

## Walking

Off by default: a window that moves over your work must be your choice. With `--walk`, pass the mouse over the avatar and leave by the left or the right: one second later it turns and walks after you, until it finds the mouse again or reaches the edge of the screen.

- Come back before the second is over, and it stays.
- Drag it, even while it walks, and it stays where you put it. It walks again the next time you brush it.
- It never walks on its own.

The plugin does not know where the mouse is on the screen: Wayland hides it, and that is a good thing. It only knows when the mouse is over the avatar, and by which side it left.

## Included avatars

| Name | Who |
| --- | --- |
| `shell` | A hermit crab carrying an old monitor instead of a sea shell |
| `owl` | A felt owl with its lantern |
| `fox` | An origami fox |
| `robot` | A tin robot with a light bulb |
| `cat` | A crocheted cat with its ball of yarn |

**They were generated with AI models, images and videos, then cut out with `ffmpeg`.**

An avatar is a folder of clips. Only `idle.webm` is required, any other file name becomes an emotion. `joy`, `think` and `yawn` are also played on their own, at random, about every 30 seconds (`MOODS` in `avatar.sh`). The others, like `cry`, wait for `play`:

```text
clips/shell/
├── cry.webm      only on demand
├── idle.webm     required, played most of the time
├── joy.webm      also played on a double click
├── think.webm
├── yawn.webm
└── walk/         optional, only for --walk
    ├── left-turn.webm     from the front to the side
    ├── left-step.webm     walking on the spot, repeated as long as needed
    ├── left-back.webm     from the side to the front
    └── right-turn.webm, right-step.webm, right-back.webm
```

`start` also takes the path of a folder, so your own avatar can stay anywhere: `./avatar.sh start ~/my-avatar`.

Clips are VP9 videos with an alpha channel, all of the same size. Each one starts and ends in the same pose, so they can follow each other in any order.

The legs of the `step` clips are made for 60 pixels per second at 420 pixels high (`PACE` in `avatar.sh`), and their last image must lead back to their first one.

## Security

`mpv` runs any command received on its control socket. The socket is created with private rights (`600`) in `$XDG_RUNTIME_DIR`, or in the temporary folder when that variable is missing. The plugin only sends the few commands listed above.

An avatar folder holds videos only: nothing in it is executed.

## Validation and limitations

- Tested on GNOME (Wayland, through XWayland) with mpv 0.42.
- Walking: tested on one screen only, not on several.
- Unkernel (Debian), best effort: works through Wayland, without any X11 package. The avatar appears in the top left corner and goes behind the other windows when you click elsewhere. Slower when the computer runs on battery.
- WSL, best effort: it also goes behind the other windows, and a shadow can appear around it.
- Not tested yet: macOS, KDE and other desktops.
- No desktop, no avatar: it does not work on a server, over SSH or in Termux.
