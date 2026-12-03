#!/bin/sh
# Remove what ./install.sh put into an LM Studio home.
#
#   ./uninstall.sh [LMSTUDIO_HOME]    default: the target of ~/.lmstudio-home-pointer, else ~/.lmstudio
#
# Order: unload the model and re-select the previous GGUF runtime (needs $LMS, a command that talks to
# THIS LM Studio, e.g. LMS=lms), check that the selection really changed, then delete the runtime folder,
# the virtual model, the placeholder GGUF and the receipt. Refuses to delete the runtime while it is still
# the selected GGUF runtime. Logs (extensions/inksplash-logs) and backups are kept.
#
# Environment: LMS (see above); INKSPLASH_DRY_RUN=1 prints the plan and changes nothing.
set -eu
die() { echo "uninstall.sh: $*" >&2; exit 1; }
default_home() {
  p=$(cat "$HOME/.lmstudio-home-pointer" 2>/dev/null || true)
  if [ -n "$p" ] && [ -d "$p" ]; then echo "$p"; else echo "$HOME/.lmstudio"; fi
}
HOME_DIR="${1:-$(default_home)}"
[ -d "$HOME_DIR" ] || die "LM Studio home $HOME_DIR not found"
HOME_DIR=$(cd "$HOME_DIR" && pwd -P)
PY=/usr/bin/python3
DRY="${INKSPLASH_DRY_RUN:-0}"
R="$HOME_DIR/extensions/inksplash-install-receipt.json"
[ -f "$R" ] || die "no receipt at $R (nothing installed?)"
get() { $PY -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2]) or "")' "$R" "$1"; }
RUNTIME_DIR=$(get runtime_dir); PDIR=$(get placeholder_dir); HDIR=$(get hub_dir)
SEL=$(get runtime); PREV=$(get previous_gguf_runtime)
[ -n "$PREV" ] || PREV="llama.cpp-mac-arm64-apple-metal-advsimd@${SEL#*@}"
case "$RUNTIME_DIR" in "$HOME_DIR"/extensions/backends/inksplash-*) ;; *) die "unexpected runtime dir $RUNTIME_DIR" ;; esac
case "$HDIR" in */hub/models/inksplash/inkling-2-mini) ;; *) die "unexpected hub dir $HDIR" ;; esac
case "$PDIR" in */inksplash/Inkling-2-Mini-InkSplash-GGUF) ;; *) die "unexpected placeholder dir $PDIR" ;; esac

cur() { $PY -I -c 'import json,sys
try:
    p=json.load(open(sys.argv[1]+"/.internal/backend-preferences-v2.json")); print(p["formatDefaults"].get("gguf",""))
except Exception: print("")' "$HOME_DIR"; }
CUR=$(cur)

if [ "$DRY" = 1 ]; then
  echo "DRY RUN (nothing is changed)"
  echo "  LM Studio home        : $HOME_DIR"
  echo "  current GGUF runtime  : ${CUR:-none}"
  if [ -n "${LMS:-}" ]; then
    echo "  would run             : $LMS unload inksplash/inkling-2-mini; $LMS unload inkling-2-mini-inksplash"
    [ "$CUR" = "${SEL%@*}" ] && echo "  would run             : $LMS runtime select '$PREV'  (then check gguf != ${SEL%@*})"
  elif [ "$CUR" = "${SEL%@*}" ]; then
    echo "  a real run would REFUSE: InkSplash runtime still selected and LMS unset"
  fi
  echo "  would delete          : $RUNTIME_DIR"
  echo "  would delete          : $HDIR (+ its parent if empty)"
  echo "  would delete          : $PDIR/Inkling-2-Mini.inksplash.gguf(.meta) (+ dirs if empty)"
  echo "  would delete          : $R"
  exit 0
fi

if [ -n "${LMS:-}" ]; then
  sh -c "$LMS unload inksplash/inkling-2-mini" >/dev/null 2>&1 || true
  sh -c "$LMS unload inkling-2-mini-inksplash" >/dev/null 2>&1 || true
  if [ "$CUR" = "${SEL%@*}" ]; then
    sh -c "$LMS runtime select '$PREV'"
    i=0; while [ "$(cur)" = "${SEL%@*}" ] && [ $i -lt 20 ]; do sleep 0.5; i=$((i + 1)); done
  fi
fi
[ "$(cur)" != "${SEL%@*}" ] || die "the InkSplash runtime is still the selected GGUF runtime. First run (against THIS LM Studio):
    lms unload inksplash/inkling-2-mini ; lms runtime select '$PREV'
  or set LMS=<lms command> and rerun."

rm -rf "$RUNTIME_DIR"
rm -rf "$HDIR"; rmdir "$(dirname "$HDIR")" 2>/dev/null || true
rm -f "$PDIR/Inkling-2-Mini.inksplash.gguf" "$PDIR/Inkling-2-Mini.inksplash.gguf.meta"; rmdir "$PDIR" 2>/dev/null || true; rmdir "$(dirname "$PDIR")" 2>/dev/null || true
rm -f "$R"
echo "removed $RUNTIME_DIR, $HDIR, $PDIR; GGUF runtime is now $(cur) (was ${SEL%@*})"
