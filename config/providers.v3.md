# providers.v3.json — Schema & Protocol Reference

> **Status:** implemented, awaiting human review. Read by `engines/*.v3.sh` when
> `ENGINE_VERSION=.v3`. `config/providers.v3.json` is
> generated, then reviewed by hand; this file describes what the engines actually read.

## Principles

1. **The config is the single source of truth.** Everything that distinguishes one provider
   from another lives here. The engines contain **no provider name, no URL, no allowlist**.
2. **The config is plain data, edited by a human.** Strings, numbers, booleans, lists, simple
   objects. No code, no jq filters, no templates. The only "mini-syntax" allowed is a
   **dotted field path** (`data.0.product_id`) that says *where to read one value* in a JSON
   response: `account.field`, `account.check.field`, `catalogue.filters[].field`,
   `variants_by`.
3. **The config says WHAT, the code knows HOW.** Each capability block names a `protocol`
   from the closed list below. A protocol is implemented once in code and reused by every
   provider that speaks it.
4. **Done criterion:** adding a provider that speaks a known protocol requires **only** a
   config entry. A genuinely new API requires one new protocol adapter in code, once.
5. **Fail loud.** The engines validate the block before any network call: unknown protocol,
   missing required field or unsupported option ⇒ clear error, nothing sent. No paid retry,
   no provider substitution. Provider error messages are shown as received.

## Compatibility

The top-level fields read by `core.sh`, `cli.sh` and `tools.sh`
(`name`, `status`, `auth`, `tor`, `url`, `models`, `inference`, `keys`, `version`, `api`,
`docs`, `default.*`) keep **exactly** their v2 meaning and values. `PROVIDERS_CONFIG` follows
`ENGINE_VERSION`, so `core.sh` reads this file for chat too.

## Top-level fields (per provider)

| Field | Type | Req. | Meaning |
|---|---|---|---|
| `name` | string | yes | Display name |
| `status` | string | yes | `stable` \| `experimental` \| `disabled` (kept in the config, refused at selection and hidden from `get_providers`) |
| `auth` | bool | yes | `false` = no API key (e.g. local) |
| `tor` | bool | yes | Per-provider routing (`PROVIDER_API_TOR` in core.sh): `true` = proxied when `USE_TOR=true`; `false` = never proxied (provider refuses Tor). Missing = refused, by core and by the engines |
| `protocol` | string | yes | Chat wire protocol: `openai-chat` \| `openai-responses` \| `anthropic-messages` (informational until the chat side migrates) |
| `url` | string | yes* | Chat endpoint (*not for `local`) |
| `claude_url` | string | no | Anthropic-compatible Messages base URL, without `/v1/messages` (Claude Code appends it). Read by `/launch claude`; set only from the provider's own documentation |
| `models` | string | no | Models catalogue URL (default catalogue source) |
| `inference` | string | no | Alternate catalogue URL (Hugging Face hub listing), used by blocks with `catalogue.source: "inference"` |
| `keys` | string | no | Where the human gets an API key |
| `version` | string | no | API version header value (anthropic) |
| `account` | object | no | Account parameter resolved at runtime (see below) |
| `api`, `docs` | | no | Documentation links — **for humans and AIs**, kept on purpose |
| `default` | object | yes | Unchanged from v2: `memory`, `model`, `max_tokens`, `vision`, `image`, `edit`, `video`, `voice` (TTS), `speech` (STT), `zdr` |

### `default.*` capability switches

`default.image|edit|video|voice|speech` stay the on/off switches. An engine refuses a
provider whose switch is `false`, even if the block exists (STT and TTS then fall back to
the `local-*` provider, as in v2). Turning a capability on = flipping the switch.

### `default.zdr`

`true` = the provider itself guarantees Zero Data Retention. When `ZDR_ENFORCED=true`, a
request is refused only if the provider does **not** declare `default.zdr: true`.

### `account` — runtime account parameter (Infomaniak `product_id`)

```json
"account": {
  "endpoint": "https://api.infomaniak.com/1/ai",
  "check": { "field": "result", "value": "success" },
  "field": "data.0.product_id",
  "placeholder": "product_id"
}
```

When a URL of this provider contains `placeholder`, the engine GETs `endpoint` with the
provider key, checks `check.field == check.value` (if `check` is set), reads `field` and
replaces `placeholder` in **this provider's** URLs only. In `--dry-run` the placeholder is
left as is (no network).

## Capability blocks

Paths: `voice.tts`, `voice.stt`, `image.t2i`, `image.i2i`, `video.t2v`, `video.i2v`, `video.v2v`.

### Common fields

| Field | Type | Meaning |
|---|---|---|
| `protocol` | string | **Required.** One name from the closed list below |
| `endpoint` | string, object | Full URL (may contain `account.placeholder`). Not used by `local-*`. In `image.i2i`, an object when the provider has two addresses: `{"single": …, "multi": …}`, for one image and for several |
| `default` | string | Default model id |
| `models` | list | Static model list. Present ⇒ `--model` must be in it (unless `variants_by: "listed"`) and no catalogue is read |
| `catalogue` | object | How to discover/check models when `models` is absent (see below) |
| `headers` | object | Extra **static** request headers, e.g. `{"ai-gateway-protocol-version": "0.0.1"}` |
| `params` | object | Static extra body fields the provider requires, merged into the JSON body, e.g. `{"hide_watermark": true}`, `{"response_format": "b64_json"}` |
| `limits` | object | `max_text` (TTS chars, default 4096), `max_prompt` (chars), `max_upload` (bytes). `max_request` is informational (not enforced) |
| `variants_by`, `variants` | string, object | Per-model overrides (see below) |
| `docs` | string | Most precise doc page for this block: the source of its values and of its `note` |
| `note` | string | Why a value is what it is, when neither the code nor the config says it. Read by people only (maintainers, auditors), never by the code: kept up to date, removed once the code or the config says it. Not a to-do list |

### `catalogue`

```json
"catalogue": {
  "url": "https://openrouter.ai/api/v1/videos/models",
  "source": "models",
  "query": "?type=tts",
  "auth": true,
  "filters": [ { "field": "input_modalities.type", "values": ["image"] } ]
}
```

- `url`: explicit catalogue URL; otherwise `source` picks the top-level URL: `models`
  (default) or `inference`.
- `query`: literal string appended to that URL (server-side filtering: needed when the
  unfiltered listing is truncated, e.g. the Hugging Face hub stops at 1000 records).
- `auth`: `false` ⇒ fetched without the key (default `true`).
- `filters`: all must match. A filter matches when the value at `field` **equals** one of
  `values`, or — if that value is a list — **contains** one of them. A path step applied to
  a list maps over its items: `input_modalities.type` on `[{type:"text"},{type:"image"}]`
  gives `["text","image"]`.
- `values_file` instead of `values`: the values are the `.models` list of that JSON file,
  next to the providers config (`{ "field": "id", "values_file": "vercel-free-models.json" }`).
  A missing or empty list is an error, never "no filter". Used when the catalogue cannot
  tell the usable models apart: `vercel_free` (free credit models, refreshed by
  `tools/vercel-free-update.sh`; `get_provider_models` in core.sh reads the same list).
- Records come from the root array or `.data[]`; the id from `id` (or `modelId`).
- Without `--model` and without `default`, the first matching record is used. Some
  protocols narrow that choice with their own metadata (see video).
- No `catalogue`, no `models`, no `default` ⇒ the engine refuses rather than guessing.

### `variants_by` / `variants` — per-model overrides

`variants_by` names how a model selects a variant; the variant's fields are merged over the
block (so a variant can change `protocol`, `endpoint`, `options`…):

- `"listed"`: key `listed` when the model is in `models`, `unlisted` otherwise
  (openai: unlisted image models go through the Responses API).
- a dotted field of the catalogue record (vercel: `type` → `language` uses chat-image,
  `image` uses the Images API).

A model matching no variant is refused.

### TTS (`voice.tts`)

| Field | Meaning |
|---|---|
| `voices` | `{ "male": "...", "female": "...", "neutral": "..." }`; gender first, then `neutral` |
| `prompts` | `{ "male": "...", "female": "...", "neutral": "..." }` system prompts for `chat-audio` (the voice is chosen by prompt) |
| `formats` | Accepted output formats, e.g. `["mp3","wav"]`, `["pcm16","wav"]`; a format outside it is refused |
| `format_default` | Format used when none is given |
| `pcm` | `{ "sample_rate": 24000, "channels": 1, "bits": 16 }` for headerless `pcm`/`pcm16`: the engine writes the WAV header itself (`printf`, no ffmpeg) |

### STT (`voice.stt`)

| Field | Meaning |
|---|---|
| `prompt` | System prompt for `chat-input-audio` |
| `results` | Results base URL for `async-transcription` |

### Image (`image.t2i`, `image.i2i`)

| Field | Meaning |
|---|---|
| `options` | Options the provider takes, among `size`, `ratio`, `format`, `resolution`. An option not listed is refused |
| `sizes`, `ratios`, `formats` | Accepted values for these options (absent ⇒ any value is passed through) |
| `resolutions` | Accepted tiers, sent the way they are spelled here (xai: `1k`). Absent ⇒ checked against the model's catalogue metadata (venice, openrouter) |
| `image_field` | Multipart field name of the source image for `openai-images-edit` (`image` or `image[]`) |
| `mask` | `true` if the edit protocol accepts `--mask` |
| `max_images` | Most images per edit (openai, vercel). `venice` and `openrouter` publish it per model in their catalogue; absent elsewhere ⇒ a single image |

### Video (`video.t2v`, `video.i2v`, `video.v2v`)

| Field | Meaning |
|---|---|
| `status` | Status/poll URL (protocols that poll elsewhere than `endpoint`) |
| `download` | Download base URL (`cyberneurova-jobs`) |
| `mapping` | Model → provider mapping URL (`fal-queue`) |
| `durations`, `resolutions`, `ratios`, `fps` | Accepted values (absent ⇒ checked against the model's catalogue metadata when the protocol publishes it). `fps` defaults to its first value |
| `poll` | `{ "interval": 5, "max": 120 }` (env `VIDEO_POLL_INTERVAL`/`VIDEO_POLL_MAX` win) |

Options a protocol cannot send are refused (e.g. `--fps` outside `zai-async`, `--frames`
outside `fal-queue`, `--ratio` for `xai-videos` i2v).

## Protocol reference (closed list)

Request → response, as implemented. Details come from the provider docs (2026-12-05).

### Chat (top-level `protocol`)
- `openai-chat` — `POST url` JSON `{model, messages, tools?}` → `choices[0].message`.
- `openai-responses` — `POST url` JSON `{model, input[], tools?}` → `output[]` (openai, xai).
- `anthropic-messages` — `POST url` + `x-api-key`, `anthropic-version: <version>` → `content[]`.

### TTS
- `openai-speech` — JSON `{model, input, voice?, response_format?}` + `params` → raw audio.
- `vercel-speech` — JSON `{text, outputFormat?}`, model in header `ai-model-id` → `{audio: <base64>}`.
- `chat-audio` — chat/completions JSON `{model, modalities:["text","audio"], audio:{voice?, format}, messages:[system: prompts[gender], user: text]}` + `params` → `choices[0].message.audio.data` (base64; wrapped to WAV with `pcm` when headerless).
- `mistral-speech` — JSON `{model, input, voice_id?, response_format?}` + `params` → `{audio_data: <base64>}`.
- `xai-tts` — JSON `{text, language, voice_id?, output_format?}`, no `model` field → raw audio.

### STT
- `openai-transcription` — multipart `file`, `model`, `response_format=json`, `language?` → `{text}`.
- `json-input-audio` — JSON `{model, input_audio:{data, format}, language?}` → `{text}` (openrouter).
- `vercel-transcription` — JSON `{audio:<base64>, mediaType}`, model in header → `{text}`.
- `chat-input-audio` — chat/completions JSON `{model, messages:[system: prompt, user: [{type:"input_audio", input_audio:{data, format}}]]}` → `choices[0].message.content`.
- `hf-binary` — `POST endpoint/<model>` raw audio bytes with its `Content-Type` → `{text}`.
- `xai-stt` — multipart, `file` last, `model` optional → `{text}` (xai; mistral, whose documented fields have no `response_format`).
- `async-transcription` — multipart submit → `{batch_id}`; poll `results/<id>`; then download `results/<id>/download` (Infomaniak).

### Local (no network, no key)
- `local-tts` — first available of `termux-tts-speak`, `espeak-ng`, `espeak`, `pico2wave`; `voices` holds the espeak variant suffixes (`+m3`, `+f2`).
- `local-stt` — `whisper-cli` with the model given by the block `default`.

### Image
- `openai-images` — JSON `{model, prompt, size?, aspect_ratio?, output_format?, resolution?}` + `params` → `data[0].b64_json | data[0].url`.
- `openai-images-edit` — multipart `image_field`, `prompt`, `model`, `mask?`, `size?` → same.
- `json-images-edit` — JSON `{model, prompt, image:{url: <data URL>}}` + `params` → same (xai).
- `openai-responses-image` — `POST endpoint` (`/v1/responses`) with the `image_generation` tool → `output[].result`.
- `chat-image` — chat/completions `{model, messages, modalities:["text","image"]}`, source image as `image_url` part for i2i → `choices[0].message.images[0].image_url.url`.
- `openrouter-images` — JSON `{model, prompt, aspect_ratio?, resolution?, input_references?}` (t2i and i2i).
- `venice-images` / `venice-images-edit` — Venice native bodies (`aspect_ratio`, `format`, `resolution` for generation, `image` as base64). Several images: `{modelId, prompt, images:[…], aspect_ratio?}` on `endpoint.multi`.
- `hf-image` — `POST endpoint/<model>` JSON `{inputs}` → raw image bytes.

### Video (asynchronous: submit → poll → download)

| Protocol | Submit body | Job id | Poll | Result |
|---|---|---|---|---|
| `venice-queue` | `{model, prompt, duration:"Ns", resolution?, aspect_ratio?, image_url?, video_url?, reference_image_urls?, reference_video_urls?, reference_audio_urls?}` | `queue_id` | `POST status {model, queue_id}` | media bytes, or `download_url` (no key) |
| `zai-async` | `{model, prompt, duration, fps, size?, image_url:[…]}` | `id` | `GET status/<id>` → `task_status` | `video_result[0].url` (no key) |
| `openrouter-videos` | `{model, prompt, duration, resolution?, aspect_ratio?, frame_images?}` | `id` | `GET endpoint/<id>` | `endpoint/<id>/content?index=0` (key) |
| `vercel-video` | `{prompt, duration, n:1, resolution?, aspect_ratio?, image?}`, header `ai-model-id` | `operation.gatewayJobId` | `POST status {operation}` | `videos[0]` url (no key) or base64 |
| `fal-queue` | `POST endpoint/<fal providerId> {prompt, image_url?, frames?}` | `request_id` | `GET <response_url>/status?_subdomain=queue` | `GET <response_url>` → `video.url` (no key) |
| `cyberneurova-jobs` | `{prompt}` | `jobId` | `GET status/<id>` | `download/<videoId>/stream` (key) |
| `xai-videos` | `{model, prompt, duration, resolution?, aspect_ratio? (t2v), image?}` | `request_id` | `GET status/<id>` | `video.url` (no key) |

Model choice from catalogue metadata when no model is given: `venice-queue` takes the first
model whose `model_spec.constraints` accept the mode, duration, resolution and ratio;
`openrouter-videos` the first whose `supported_durations` (and `supported_frame_images`
for i2v) accept the request. `fal-queue` checks the model's live fal-ai mapping first.

## Engine guarantees (code side, not config)

- Tor: `USE_TOR` is the master switch; a request is proxied only when it is `true` and the
  provider declares `tor: true`. Tor on without a proxy, or no `tor` field ⇒ refused.
- The provider key is sent **only** to origins present in that provider's config entry
  (`docs`, `api` and `keys` excluded). URLs returned by an API (CDN links) are fetched
  without the key; `fal-queue` result URLs are rebased on the configured endpoint.
- `--dry-run` on every engine prints the request as JSON (key shown as `<redacted>`),
  reads no key and sends nothing.
- Work directories are removed once the final file is published. A video job keeps
  `job.json` (version 3) while pending, for `--resume`.
- The `~/.debug` switch (`set -x`) is present in every engine.
