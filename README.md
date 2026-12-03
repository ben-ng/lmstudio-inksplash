# lmstudio-inksplash

Run **Inkling 2 Mini** in [LM Studio](https://lmstudio.ai) on the
[InkSplash](https://github.com/wtfsayo/inksplash-m1) engine (Metal, speculative decoding with the DFlash2
draft) on M1/M2 Macs. It shows up in LM Studio as an ordinary model, `inksplash/inkling-2-mini`. You can use it
from the chat UI, from `lms`, and from the OpenAI-compatible API, and it JIT-loads and unloads like any other model.

> Unofficial. Not affiliated with LM Studio (Element Labs) or Inco. It relies on undocumented LM Studio
> internals, so any LM Studio update can break it.

**Measured (M1 Max):** decode 21.1 → 69.7 tok/s (geometric mean over the benchmark prompts). That's about 3.3x
compared with LM Studio's own Inkling 2 Mini (NVFP4 MLX build). Going through LM Studio costs nothing measurable compared
with calling InkSplash directly.

## How it works

LM Studio 0.4 runs GGUF models through a llama.cpp runtime whose `llama-server` speaks an HTTP "engine
protocol". `install.sh` installs a **copy** of the stock runtime (`llama.cpp-mac-arm64-apple-metal-advsimd`,
tested with 2.84.0) under a new name and makes `inksplash-shim` (a small Python script) its executable.

- A tiny **placeholder GGUF** (`Inkling-2-Mini.inksplash.gguf`, ~12 MB, no weights) makes LM Studio list
  the model. It's generated from Inkling's own tokenizer and chat template, so token counts and template
  rendering match the real model. A hub "virtual model" adds a *Reasoning Effort* setting.
- When LM Studio loads the placeholder, the shim starts InkSplash's `serve.py` and a CPU-only stock
  `llama-server` on the placeholder's `.meta` twin. The `llama-server` answers `/props`, `/tokenize`, and
  `/apply-template`. The shim forwards chat completions to InkSplash and everything else to the
  metadata server. Unload, TTL expiry, a JIT switch, or a crash of LM Studio's engine process stops both.
- **Every other GGUF model** is `exec`'d straight into the stock `llama-server` with the same arguments, with no
  proxy in between.

## Requirements

- Apple Silicon **M1 or M2** Mac with enough memory for the engine (it uses ~18 GB; see the engine's README).
- macOS and **Xcode with the Metal toolchain**, as required by the
  [engine's README](https://github.com/wtfsayo/inksplash-m1#readme).
- **LM Studio 0.4.x** with the **llama.cpp runtime 2.84.0** (`llama.cpp-mac-arm64-apple-metal-advsimd`) downloaded.
- [`uv`](https://docs.astral.sh/uv/) and a Python ≥ 3.10 it can find (`uv python install 3.13`).

## Setup

1. **Build the engine** by following its README:
   ```sh
   git clone https://github.com/wtfsayo/inksplash-m1 ~/inksplash-m1
   cd ~/inksplash-m1 && make -j all
   ```
2. **Download the weights.** The engine needs **pure-affine 4-bit** weights. The current `main` of the MLX
   repo fails with `quantization must use affine quantization`, so pin the revision:
   ```sh
   hf download netprojects/Inkling-2-Mini-MLX-4bit --revision 02e25203d6ebcf83279c33bf34cebea336d057a1 \
       --local-dir ~/models/Inkling-2-Mini-MLX-4bit
   hf download incoai/Inkling-2-Mini-DFlash2 --local-dir ~/models/Inkling-2-Mini-DFlash2   # draft model
   ```
   The draft model is [incoai/Inkling-2-Mini-DFlash2](https://huggingface.co/incoai/Inkling-2-Mini-DFlash2).
3. **Assemble** the model directory with the engine's script (it creates links and copies nothing):
   ```sh
   cd ~/inksplash-m1 && python3 bench/inkling/assemble.py ~/models/Inkling-2-Mini-MLX-4bit \
       ~/models/inkling-splash --dflash2 ~/models/Inkling-2-Mini-DFlash2
   ```
   Before you continue, check that `bench/inkling/serve.py --model ~/models/inkling-splash` works on its own
   (see the engine's README).
4. **Install** into LM Studio. Quit any chats first; the script refuses to run while a GGUF model is loaded:
   ```sh
   git clone https://github.com/ben-ng/lmstudio-inksplash && cd lmstudio-inksplash
   INKSPLASH_DRY_RUN=1 LMS=lms ./install.sh    # prints the plan and writes nothing
   LMS=lms ./install.sh                        # installs and selects the runtime for GGUF
   ```
   The install step downloads serve.py's Python requirements into uv's cache, because LM Studio later starts
   it with `uv run --offline`. It also downloads `gguf` + `numpy` to generate the placeholder.
5. In LM Studio, load **inksplash/inkling-2-mini**, or call the API with `"model": "inksplash/inkling-2-mini"`.
   The first load takes ~20-40 s.

### Configuration (environment variables for `install.sh`)

| Variable | Default |
|---|---|
| `INKSPLASH_REPO` (built engine checkout) | `~/inksplash-m1` |
| `INKSPLASH_MODEL_DIR` (assembled model) | `~/models/inkling-splash` |
| `INKSPLASH_TOKENIZER_DIR` | `$INKSPLASH_MODEL_DIR/tokenizer` |
| `INKSPLASH_UV` / `INKSPLASH_PYTHON` | `command -v uv` / `uv python find '>=3.10'` |
| `INKSPLASH_UV_CACHE` | uv's default cache |
| `INKSPLASH_MAX_CONTEXT` | `65536` (LM Studio's context length is clamped to this) |
| `INKSPLASH_LOG_DIR` | `<LM Studio home>/extensions/inksplash-logs` |
| `MODELS_DIR` | LM Studio's `downloadsFolder` setting, else `<home>/models` |
| `LMS` | unset: print the `lms runtime select` command instead of running it |

The LM Studio home is the first argument. It defaults to the target of `~/.lmstudio-home-pointer`, else
`~/.lmstudio`. Pass a different directory to install into a test copy.

## Uninstall

```sh
LMS=lms ./uninstall.sh            # INKSPLASH_DRY_RUN=1 to preview
```

This unloads the model and re-selects the GGUF runtime you had before. Then it deletes the runtime copy, the
placeholder, the hub model, and the install receipt. Logs and any backups under `extensions/` are kept.

## Caveats

- **Undocumented internals.** The runtime layout, the engine protocol, and `backend-preferences-v2.json`
  aren't public APIs. Any LM Studio update can break this, including a new llama.cpp runtime version. After an
  update, uninstall and re-run `install.sh`; it copies the newest stock runtime it finds.
- **The custom runtime applies to all GGUF models.** It's selected as *the* GGUF runtime, and every other GGUF
  passes straight through to the stock `llama-server`. If the stock runtime gets re-selected,
  `inksplash/inkling-2-mini` fails to load until you select the InkSplash runtime again.
- **LM Studio's memory accounting is wrong** for this model. LM Studio sees a ~12 MB file, while InkSplash
  really uses ~18 GB. The hub model declares a 24 GB minimum, but LM Studio's guardrails won't protect you
  reliably.
- **Turn OFF "Only Keep Last JIT Loaded Model" and use an idle unload timeout (TTL) instead.** Otherwise a JIT
  load of Inkling while another model is generating aborts that model with
  `Engine protocol startup was aborted`.
- Chat completions only. `/v1/completions`, embeddings, and rerank return 501. InkSplash runs one request at a
  time. `reasoning_effort` works with the model id `inksplash/inkling-2-mini`.
- Logs: `extensions/inksplash-logs/` (shim, InkSplash, and metadata-server logs per load).

## License

MIT (see [LICENSE](LICENSE)). This covers only the wrapper in this repo. The InkSplash engine (Apache-2.0),
the Inkling weights, and LM Studio have their own licenses, and none of them are included here.
