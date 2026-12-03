#!/bin/sh
# Install the InkSplash runtime + the "inksplash/inkling-2-mini" model into an LM Studio home.
#
#   ./install.sh [LMSTUDIO_HOME]      default: the target of ~/.lmstudio-home-pointer, else ~/.lmstudio
#
# What it does (all reversible with ./uninstall.sh):
#   1. copies the newest stock llama.cpp-mac-arm64-apple-metal-advsimd-<v> runtime to
#      extensions/backends/inksplash-mac-arm64-apple-metal-advsimd-<v> and points its engine-protocol
#      executable at inksplash-shim (every other GGUF model is exec'd straight into the stock llama-server)
#   2. writes inksplash-config.json in that copy (how to start InkSplash's serve.py)
#   3. generates the placeholder GGUF from the model's tokenizer and puts it in
#      <models>/inksplash/Inkling-2-Mini-InkSplash-GGUF/
#   4. puts the virtual model (reasoning-effort field, 24 GB memory hint) in hub/models/inksplash/inkling-2-mini/
#   5. writes extensions/inksplash-install-receipt.json (paths + previous GGUF runtime selection)
#   6. selects the runtime for GGUF if $LMS is set (e.g. LMS=lms), otherwise prints the command.
#      With $LMS set it first refuses if any GGUF model is loaded, and afterwards checks that
#      backend-preferences-v2.json really has the new GGUF selection.
#
# Environment:
#   INKSPLASH_REPO        InkSplash engine checkout, built (default ~/inksplash-m1)
#   INKSPLASH_MODEL_DIR   assembled model dir from the engine's assemble.py (default ~/models/inkling-splash)
#   INKSPLASH_TOKENIZER_DIR  tokenizer.json + chat_template.jinja (default $INKSPLASH_MODEL_DIR/tokenizer)
#   INKSPLASH_UV          uv executable (default: `command -v uv`)
#   INKSPLASH_PYTHON      absolute Python >= 3.10 for serve.py (default: `uv python find '>=3.10'`).
#                         Pinned because LM Studio's environment can make uv pick an older Python.
#   INKSPLASH_UV_CACHE    UV_CACHE_DIR for serve.py (default: uv's own default)
#   INKSPLASH_MAX_CONTEXT 65536 (InkSplash --context = LM Studio's context length, clamped to this)
#   INKSPLASH_LOG_DIR     <LMSTUDIO_HOME>/extensions/inksplash-logs
#   MODELS_DIR            LM Studio models folder (default: settings.json downloadsFolder, else <home>/models)
#   LMS                   optional command for `runtime select`, e.g. "lms"
#   INKSPLASH_DRY_RUN=1   run every read-only check, print what would be written/run, write nothing
#                         (the only command it may run is "$LMS ps --json", read-only)
#   INKSPLASH_FORCE=1     install even though a GGUF model is loaded (not recommended)
set -eu
die() { echo "install.sh: $*" >&2; exit 1; }
default_home() {
  p=$(cat "$HOME/.lmstudio-home-pointer" 2>/dev/null || true)
  if [ -n "$p" ] && [ -d "$p" ]; then echo "$p"; else echo "$HOME/.lmstudio"; fi
}
HOME_DIR="${1:-$(default_home)}"
[ -d "$HOME_DIR" ] || die "LM Studio home $HOME_DIR not found"
HOME_DIR=$(cd "$HOME_DIR" && pwd -P)
SRC=$(cd "$(dirname "$0")" && pwd -P)
PY=/usr/bin/python3
DRY="${INKSPLASH_DRY_RUN:-0}"
[ -d "$HOME_DIR/extensions/backends" ] || die "$HOME_DIR/extensions/backends not found (not an LM Studio home?)"

REPO="${INKSPLASH_REPO:-$HOME/inksplash-m1}"
MODEL_DIR="${INKSPLASH_MODEL_DIR:-$HOME/models/inkling-splash}"
TOKDIR="${INKSPLASH_TOKENIZER_DIR:-$MODEL_DIR/tokenizer}"
UV="${INKSPLASH_UV:-$(command -v uv || true)}"
[ -n "$UV" ] || die "uv not found (install it, or set INKSPLASH_UV)"
PYTHON="${INKSPLASH_PYTHON:-$("$UV" python find '>=3.10' 2>/dev/null || true)}"
[ -n "$PYTHON" ] || die "no Python >= 3.10 found by uv (run: uv python install 3.13, or set INKSPLASH_PYTHON)"
UVC="${INKSPLASH_UV_CACHE:-}"
MAXC="${INKSPLASH_MAX_CONTEXT:-65536}"
LOGD="${INKSPLASH_LOG_DIR:-$HOME_DIR/extensions/inksplash-logs}"
for f in "$REPO/bench/inkling/serve.py" "$REPO/build/splash" "$REPO/install/requirements.txt" "$MODEL_DIR/config.json" \
         "$TOKDIR/tokenizer.json" "$TOKDIR/chat_template.jinja" "$UV" "$PYTHON" \
         "$SRC/runtime/inksplash-shim" "$SRC/make_placeholder.py" "$SRC/hub/inkling-2-mini/model.yaml" "$SRC/hub/inkling-2-mini/manifest.json"; do
  [ -e "$f" ] || die "missing $f"
done
MODELS="${MODELS_DIR:-$($PY -I -c 'import json,sys
try: print(json.load(open(sys.argv[1]+"/settings.json")).get("downloadsFolder") or "")
except Exception: print("")' "$HOME_DIR")}"
[ -n "$MODELS" ] || MODELS="$HOME_DIR/models"
[ -d "$MODELS" ] || die "models folder $MODELS not found"

# 1. newest stock llama.cpp runtime that speaks the engine protocol (llama-server)
BASE=$($PY -I - "$HOME_DIR/extensions/backends" <<'EOF'
import json, os, sys
root = sys.argv[1]; best = None
for d in os.listdir(root):
    if not d.startswith("llama.cpp-mac-arm64-apple-metal-advsimd-"):
        continue
    try:
        m = json.load(open(os.path.join(root, d, "backend-manifest.json")))
    except Exception:
        continue
    eps = m.get("engine_protocol_server") or {}
    if eps.get("runtime_kind") != "llama-server" or not os.path.exists(os.path.join(root, d, eps.get("executable_relative_path", ""))):
        continue
    v = tuple(int(x) for x in m["version"].split("."))
    if best is None or v > best[0]:
        best = (v, d, m["version"])
print(f"{best[1]} {best[2]}" if best else "")
EOF
)
[ -n "$BASE" ] || die "no stock llama.cpp runtime with an engine_protocol_server (llama-server) found; this LM Studio is not supported"
BASE_DIR="$HOME_DIR/extensions/backends/${BASE% *}"; VER="${BASE#* }"
NAME=inksplash-mac-arm64-apple-metal-advsimd
TARGET="$HOME_DIR/extensions/backends/$NAME-$VER"
STAGE="$HOME_DIR/extensions/.inksplash-staging-$$"
PSTAGE="$HOME_DIR/extensions/.inksplash-placeholder-$$"
PDIR="$MODELS/inksplash/Inkling-2-Mini-InkSplash-GGUF"
HDIR="$HOME_DIR/hub/models/inksplash/inkling-2-mini"
RECEIPT="$HOME_DIR/extensions/inksplash-install-receipt.json"
PH=Inkling-2-Mini.inksplash.gguf
prefs_gguf() { $PY -I -c 'import json,sys
try:
    p=json.load(open(sys.argv[1]+"/.internal/backend-preferences-v2.json")); n=p["formatDefaults"].get("gguf",""); print(n+"@"+p["versions"].get(n,"") if n else "")
except Exception: print("")' "$HOME_DIR"; }
PREV=$(prefs_gguf)
case "$PREV" in "$NAME"@*) PREV="llama.cpp-mac-arm64-apple-metal-advsimd@$VER" ;; esac  # reinstall: fall back to stock

LOADED=""
if [ -n "${LMS:-}" ]; then
  LOADED=$(sh -c "$LMS ps --json" | $PY -I -c 'import json,sys
print(" ".join(m.get("identifier") or m.get("modelKey") or "?" for m in json.load(sys.stdin) if m.get("format")=="gguf"))') \
    || die "could not read '$LMS ps --json'"
fi
uvrun() { if [ -n "$UVC" ]; then UV_CACHE_DIR="$UVC" "$UV" run --python "$PYTHON" --no-project "$@"; else "$UV" run --python "$PYTHON" --no-project "$@"; fi; }

if [ "$DRY" = 1 ]; then
  echo "DRY RUN (nothing is written, no runtime is selected)"
  echo "  LM Studio home       : $HOME_DIR"
  echo "  models folder        : $MODELS"
  echo "  base stock runtime   : $BASE_DIR (version $VER)"
  echo "  copy runtime         : cp -Rp $BASE_DIR -> $STAGE, then mv -> $TARGET"
  [ -e "$TARGET" ] && echo "  existing target      : $TARGET would be moved to $HOME_DIR/extensions/inksplash-backups/<stamp>/"
  echo "  in the copy          : add inksplash-shim; edit backend-manifest.json (name $NAME, executable inksplash-shim),"
  echo "                         engine-protocol-server-artifacts.json, display-data.json; write inksplash-config.json:"
  echo "                         repo=$REPO model=$MODEL_DIR uv=$UV python=$PYTHON uv_cache=${UVC:-<uv default>} max_context=$MAXC log_dir=$LOGD"
  echo "  smoke test           : $STAGE/inksplash-shim --version (passthrough to the copied llama-server --version)"
  echo "  warm uv cache        : (cd $REPO && uv run --python $PYTHON --no-project --with-requirements install/requirements.txt --with transformers python -c pass)"
  echo "  placeholder          : make_placeholder.py $TOKDIR -> $PDIR/$PH (+ .meta)"
  echo "  virtual model        : mkdir -p $HDIR; copy model.yaml, manifest.json"
  echo "  log dir              : mkdir -p $LOGD"
  echo "  receipt              : $RECEIPT (previous GGUF runtime: ${PREV:-none recorded})"
  if [ -n "${LMS:-}" ]; then
    echo "  GGUF models loaded   : ${LOADED:-none}$( [ -n "$LOADED" ] && echo '  -> a real run would REFUSE (unload them first or INKSPLASH_FORCE=1)' || true)"
    echo "  then run             : $LMS runtime select '$NAME@$VER'   and check backend-preferences-v2.json gguf == $NAME"
  else
    echo "  runtime select       : not run (LMS unset); would print: lms runtime select '$NAME@$VER'"
  fi
  exit 0
fi

[ -z "$LOADED" ] || [ "${INKSPLASH_FORCE:-0}" = 1 ] || die "GGUF model(s) loaded in this LM Studio: $LOADED. Unload them first (or INKSPLASH_FORCE=1)."

# serve.py runs with `uv run --offline` under LM Studio, so resolve its environment once now (needs network)
echo "resolving serve.py's Python environment with uv (first time downloads its requirements)"
(cd "$REPO" && uvrun --with-requirements install/requirements.txt --with transformers python -c pass) \
  || die "uv could not build serve.py's environment"

echo "base runtime: $BASE_DIR"
trap 'rm -rf "$STAGE" "$PSTAGE"' EXIT  # leftover staging copies on any failure
rm -rf "$STAGE" "$PSTAGE"; mkdir -p "$PSTAGE"
echo "generating placeholder GGUF from $TOKDIR"
uvrun --with gguf --with numpy python "$SRC/make_placeholder.py" "$TOKDIR" "$PSTAGE/$PH" "$MAXC" >/dev/null \
  || die "placeholder generation failed"
cp -Rp "$BASE_DIR" "$STAGE"
cp "$SRC/runtime/inksplash-shim" "$STAGE/inksplash-shim"; chmod 755 "$STAGE/inksplash-shim"
$PY -I - "$STAGE" "$NAME" "$VER" "$REPO" "$MODEL_DIR" "$UV" "$PYTHON" "$UVC" "$MAXC" "$LOGD" <<'EOF'
import json, os, sys
st, name, ver, repo, model, uv, py, uvc, maxc, logd = sys.argv[1:]
m = json.load(open(f"{st}/backend-manifest.json"))
m["name"], m["version"] = name, ver
m["engine_protocol_server"]["executable_relative_path"] = "inksplash-shim"
json.dump(m, open(f"{st}/backend-manifest.json", "w"), indent=2)
a = json.load(open(f"{st}/engine-protocol-server-artifacts.json"))
a["executable_relative_path"] = "inksplash-shim"
if not any(f["relative_path"] == "inksplash-shim" for f in a["files"]):
    a["files"].append({"relative_path": "inksplash-shim", "executable": True})
json.dump(a, open(f"{st}/engine-protocol-server-artifacts.json", "w"), indent=2)
d = json.load(open(f"{st}/display-data.json"))
for _, v in d:
    v["displayName"] = f"InkSplash + Metal llama.cpp {ver}"
    v["description"] = "Stock Metal llama.cpp for every GGUF model; the Inkling 2 Mini placeholder (*.inksplash.gguf) runs on InkSplash"
    v["releaseNotes"] = [{"version": ver, "releaseNotes": f"llama.cpp-mac-arm64-apple-metal-advsimd {ver} + inksplash-shim"}]
json.dump(d, open(f"{st}/display-data.json", "w"))
env = {"HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1"}
if uvc:
    env["UV_CACHE_DIR"] = uvc
cfg = {"command": [uv, "run", "--python", py, "--offline", "--no-project", "--with-requirements", "install/requirements.txt",
                   "--with", "transformers", "python", "bench/inkling/serve.py", "--model", model, "--host", "127.0.0.1",
                   "--port", "{port}", "--context", "{context}", "--log", "{log_dir}/inksplash-server-{stamp}.jsonl"],
       "cwd": repo, "env": env,
       "min_context": 8192, "max_context": int(maxc), "startup_timeout_s": 600, "kill_timeout_s": 15, "log_dir": logd}
json.dump(cfg, open(f"{st}/inksplash-config.json", "w"), indent=2)
EOF
# smoke test: the shim must pass non-InkSplash invocations straight to the stock llama-server
"$STAGE/inksplash-shim" --version 2>&1 | grep -q -i version || die "smoke test failed: shim passthrough to llama-server --version"

if [ -e "$TARGET" ]; then
  B="$HOME_DIR/extensions/inksplash-backups/$(date +%Y%m%d-%H%M%S)"; mkdir -p "$B"; mv "$TARGET" "$B/"; echo "backed up old runtime to $B"
fi
mv "$STAGE" "$TARGET"

mkdir -p "$PDIR"; cp "$PSTAGE/$PH" "$PSTAGE/$PH.meta" "$PDIR/"
mkdir -p "$HDIR"; cp "$SRC/hub/inkling-2-mini/model.yaml" "$SRC/hub/inkling-2-mini/manifest.json" "$HDIR/"
mkdir -p "$LOGD"

$PY -I - "$RECEIPT" "$TARGET" "$PDIR" "$HDIR" "$NAME@$VER" "$PREV" <<'EOF'
import json, sys, time
out, target, pdir, hdir, sel, prev = sys.argv[1:]
json.dump({"installed_at": time.strftime("%Y-%m-%d %H:%M:%S"), "runtime_dir": target, "placeholder_dir": pdir,
           "hub_dir": hdir, "runtime": sel, "previous_gguf_runtime": prev}, open(out, "w"), indent=2)
EOF
echo "installed runtime $NAME@$VER -> $TARGET"
echo "placeholder        -> $PDIR"
echo "virtual model      -> $HDIR (API model id: inksplash/inkling-2-mini)"
echo "previous GGUF runtime: ${PREV:-unknown}"
if [ -n "${LMS:-}" ]; then
  sh -c "$LMS runtime select '$NAME@$VER'"
  i=0; while [ "$(prefs_gguf)" != "$NAME@$VER" ] && [ $i -lt 20 ]; do sleep 0.5; i=$((i + 1)); done
  [ "$(prefs_gguf)" = "$NAME@$VER" ] || die "runtime select did not take effect (backend-preferences-v2.json gguf = '$(prefs_gguf)'); roll back with ./uninstall.sh"
  echo "GGUF runtime selected: $(prefs_gguf)"
else
  echo "NEXT: select it for GGUF in THIS LM Studio:  lms runtime select '$NAME@$VER'   (or Settings > Runtime > GGUF)"
fi
