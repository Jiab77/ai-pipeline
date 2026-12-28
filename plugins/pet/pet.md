# Pet plugin

A small animated character that lives on the desktop, above the other windows, without frame or background. It breathes, plays an emotion now and then, reacts to the mouse and, if you want, follows it.

The plugin only plays ready-made clips with `mpv`: no installation, no network, no autostart. The pipeline tells it when to think, rejoice or cry, never what is said in the conversations.

## Requirements

- A graphical desktop. On Linux the window goes through X11 (XWayland under Wayland), because a Wayland window can neither place itself nor stay on top.
- `mpv` 0.39 or later, built with the `libvpx-vp9` decoder, the one that keeps the transparency.
- `socat` and `jq`, already used by the pipeline.
- `xdotool`, only for walking (Linux).

```bash
# Debian / Ubuntu
sudo apt install mpv socat jq xdotool

# Arch Linux
sudo pacman -S mpv socat jq xdotool
```

## Commands

```bash
./pet.sh start            # Show the default character
./pet.sh start owl        # Show another one
./pet.sh start --walk     # Same, and it follows the mouse when you brush it
./pet.sh play cry         # Play an emotion, then go back to idle
./pet.sh list             # Available characters and their emotions
./pet.sh stop             # Say goodbye
```

| Mouse | Effect |
| --- | --- |
| Drag | Moves the character |
| Double click | Joy |
| Double right click | Closes it |

| Variable | Meaning |
| --- | --- |
| `PET_ENABLED` | `true`: starts with the chat (`false`) |
| `PET_NAME` | Default character (`shell`) |
| `PET_SIZE` | Height on screen in pixels (`420`, the size of the clips) |
| `PET_WALK` | `true`: always start with `--walk` (`false`, but `true` when started by the chat) |

> [!NOTE]
> Set these variables in `config/cli.conf` file.

Any script can call `play`, for example to know from afar how a long command ended:

```bash
./build.sh && ./pet.sh play joy || ./pet.sh play cry
```

## Walking

Off by default: a window that moves over your work must be your choice. With `--walk`, pass the mouse over the character and leave by the left or the right: one second later it turns and walks after you, until it finds the mouse again or reaches the edge of the screen.

- Come back before the second is over, and it stays.
- Drag it, even while it walks, and it stays where you put it. It walks again the next time you brush it.
- It never walks on its own.

The plugin does not know where the mouse is on the screen: Wayland hides it, and that is a good thing. It only knows when the mouse is over the character, and by which side it left.

## Characters

| Name | Who |
| --- | --- |
| `shell` | A hermit crab carrying an old monitor instead of a sea shell |
| `owl` | A felt owl with its lantern |
| `fox` | An origami fox |
| `robot` | A tin robot with a light bulb |
| `cat` | A crocheted cat with its ball of yarn |

**They were generated with AI models, images and videos, then cut out with `ffmpeg`.**

A character is a folder of clips. Only `idle.webm` is required, any other file name becomes an emotion. `joy`, `think` and `yawn` are also played on their own, at random, about every 30 seconds (`MOODS` in `pet.sh`). The others, like `cry`, wait for `play`:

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

`start` also takes the path of a folder, so your own character can stay anywhere: `./pet.sh start ~/my-character`.

Clips are VP9 videos with an alpha channel, all of the same size. Each one starts and ends in the same pose, so they can follow each other in any order.

The legs of the `step` clips are made for 60 pixels per second at 420 pixels high (`PACE` in `pet.sh`), and their last image must lead back to their first one.

## Security

`mpv` runs any command received on its control socket. The socket is created with private rights (`600`) in `$XDG_RUNTIME_DIR`, or in the temporary folder when that variable is missing. The plugin only sends the few commands listed above.

A character folder holds videos only: nothing in it is executed.

## Validation and limitations

- Tested on GNOME (Wayland, through XWayland) with mpv 0.42.
- Walking: tested on one screen only, not on several.
- Not tested yet: macOS, WSL, KDE and other desktops.
- No desktop, no character: it does not work on a server, over SSH or in Termux.
