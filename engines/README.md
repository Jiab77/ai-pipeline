# Engines

The image, video, voice and speech engines of the AI Pipeline. `core.sh` and `tools.sh` load them, and each one also works on its own from the command line. They are not plugins: those live in [`../plugins/`](../plugins/).

The **v3 engines** are the default (`ENGINE_VERSION`, see the [settings](../README.md)). Each file's version is in its header.

| Engine | What it does | Main functions |
| --- | --- | --- |
| [`image.v3.sh`](image.v3.sh) | Creates an image from a text, or edits one | `generate_image`, `modify_image` |
| [`video.v3.sh`](video.v3.sh) | Creates a video from a text, an image or another video, waits for it and checks it | `generate_video` |
| [`voice.v3.sh`](voice.v3.sh) | Text to speech, replay and pause. Local: `termux-tts-speak`, `espeak-ng`, `espeak` or `pico2wave` | `generate_speech`, `voice_replay_last_audio`, `voice_toggle_pause` |
| [`speech.v3.sh`](speech.v3.sh) | Speech to text, and dictation. Local: `whisper.cpp` | `transcribe_audio`, `voice_toggle_record` |
| [`common.v3.sh`](common.v3.sh) | What the four others share: configuration, keys, Tor, requests, model lists. Sourced only | `ev3_*` |

## How they work

- **They know protocols, not providers.** Addresses, models, limits and voices are in [`config/providers.v3.json`](../config/providers.v3.json), explained in [`providers.v3.md`](../config/providers.v3.md). A new provider that speaks a known protocol only needs an entry there.
- **Never pay twice.** Nothing is retried on its own, no provider replaces another, and an option the provider does not accept is refused before anything is sent. A video job that was interrupted continues with `--resume`.
- **Keys stay home.** A key is only sent to the addresses written in its own provider's entry.
- **Tor.** With `USE_TOR`, each provider's `tor` field decides. A provider without this field is refused.
- **Zero data retention.** When it is enforced, only the providers that declare it are used.
- **Clean files.** Metadata is removed from what is created.
- **Portable.** Bash 3.2 and later: Linux, macOS, Termux.

## On the command line

From the root of the repository:

```bash
./engines/image.v3.sh --help
./engines/video.v3.sh --help
./engines/voice.v3.sh --help
./engines/speech.v3.sh --help
```

`--dry-run` prints the request that would be sent, and sends nothing.

## Previous engines (v2)

`image.v2.sh`, `video.v2.sh`, `voice.v2.sh` and `speech.v2.sh` are kept until v3 is validated, with what they share in `common.v2.sh`. `ENGINE_VERSION=".v2"` brings them back, with their own [`config/providers.v2.json`](../config/providers.v2.json).
