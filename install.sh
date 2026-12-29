#!/usr/bin/env bash
# Install omarchy-vr (host Emersia binaries, presence daemon, VR audio routing,
# Hyprland layout/bindings, Quickshell highlight border, and Omarchy bar widget).
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
INSTALL_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/omarchy-vr"
BIN_DIR="$HOME/.local/bin"
SYSTEMD_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
HYPR_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/hypr"
PLUGIN_ID="allanclempe.quest-vr"
PLUGIN_DST="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins/$PLUGIN_ID"

EMERSIA_REPO="${EMERSIA_REPO:-https://github.com/allanclempe/emersia.git}"
EMERSIA_BRANCH="${EMERSIA_BRANCH:-omarchy-vr}"
EMERSIA_SRC="${EMERSIA_SRC:-$INSTALL_DIR/emersia}"
EMERSIA_APK_URL="${EMERSIA_APK_URL:-}"

SKIP_EMERSIA=0
BUILD_APK=0
ENCODER=""

usage() {
  cat <<'EOF'
Usage: ./install.sh [options]

Options:
  --skip-emersia        Do not clone/build emersia-daemon and emersia CLI
  --build-apk           Also build emersia.apk locally (requires Android SDK/NDK)
  --encoder <mode>      Emersia encoder: sw, vaapi, or auto (default: sw on aarch64, auto on x86_64)
  -h, --help            Show this help
EOF
}

while (($#)); do
  case "$1" in
    --skip-emersia) SKIP_EMERSIA=1 ;;
    --build-apk)    BUILD_APK=1 ;;
    --encoder)      ENCODER="${2:-}"; shift ;;
    -h|--help)      usage; exit 0 ;;
    *)              echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
  esac
  shift
done

if [[ -z $ENCODER ]]; then
  if [[ $(uname -m) == "aarch64" ]]; then
    ENCODER="sw"
  else
    ENCODER="auto"
  fi
fi

need() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "Missing required command: $1" >&2
    exit 1
  }
}

need jq
need ffmpeg
need pactl
need quickshell
need gum
(( SKIP_EMERSIA )) || { need git; need cargo; }

echo "==> Installing omarchy-vr files to $INSTALL_DIR"
mkdir -p "$INSTALL_DIR"/{bin,monitor-border} "$BIN_DIR" "$SYSTEMD_DIR"
install -m 0755 \
  "$REPO_DIR/bin/vr-presence-daemon.sh" \
  "$REPO_DIR/bin/omarchy-vr-ctl" \
  "$REPO_DIR/bin/omarchy-vr-tui" \
  "$REPO_DIR/bin/build-emersia-apk.sh" \
  "$REPO_DIR/bin/android29-clang" \
  "$INSTALL_DIR/bin/"
install -m 0644 "$REPO_DIR/monitor-border/shell.qml" "$INSTALL_DIR/monitor-border/shell.qml"
ln -sfn "$INSTALL_DIR/bin/omarchy-vr-ctl" "$BIN_DIR/omarchy-vr-ctl"
ln -sfn "$INSTALL_DIR/bin/omarchy-vr-tui" "$BIN_DIR/omarchy-vr-tui"

if (( ! SKIP_EMERSIA )); then
  echo "==> Fetching Emersia ($EMERSIA_REPO @ $EMERSIA_BRANCH)"
  if [[ -d $EMERSIA_SRC/.git ]]; then
    git -C "$EMERSIA_SRC" fetch origin "$EMERSIA_BRANCH" --depth 1
    git -C "$EMERSIA_SRC" checkout -B "$EMERSIA_BRANCH" FETCH_HEAD
  else
    git clone --depth 1 --branch "$EMERSIA_BRANCH" "$EMERSIA_REPO" "$EMERSIA_SRC"
  fi

  echo "==> Building emersia-daemon and emersia CLI (release)"
  cargo build --release --manifest-path "$EMERSIA_SRC/host/Cargo.toml" \
    --bin emersia-daemon --bin emersia
  install -m 0755 \
    "$EMERSIA_SRC/host/target/release/emersia-daemon" \
    "$EMERSIA_SRC/host/target/release/emersia" \
    "$BIN_DIR/"
fi

if [[ -n $EMERSIA_APK_URL ]]; then
  echo "==> Downloading emersia.apk from $EMERSIA_APK_URL"
  curl -fsSL -o "$INSTALL_DIR/emersia.apk" "$EMERSIA_APK_URL"
elif (( BUILD_APK )); then
  echo "==> Building emersia.apk locally"
  OMARCHY_VR_DIR="$INSTALL_DIR" EMERSIA_SRC="$EMERSIA_SRC" "$INSTALL_DIR/bin/build-emersia-apk.sh"
  cp "$EMERSIA_SRC/client/android/build/emersia.apk" "$INSTALL_DIR/emersia.apk"
fi

echo "==> Installing Omarchy bar plugin ($PLUGIN_ID)"
rm -rf "$PLUGIN_DST"
mkdir -p "$PLUGIN_DST/i18n"
install -m 0644 "$REPO_DIR/omarchy-plugin/$PLUGIN_ID/manifest.json" "$PLUGIN_DST/manifest.json"
install -m 0644 "$REPO_DIR/omarchy-plugin/$PLUGIN_ID/BarWidget.qml" "$PLUGIN_DST/BarWidget.qml"
install -m 0644 "$REPO_DIR/omarchy-plugin/$PLUGIN_ID/i18n/en.json" "$PLUGIN_DST/i18n/en.json"
if command -v omarchy >/dev/null 2>&1; then
  omarchy plugin validate "$PLUGIN_DST"
  omarchy bar put "$PLUGIN_ID" --section right >/dev/null 2>&1 || true
fi

echo "==> Installing Hyprland VR monitor & workspace binding snippets"
mkdir -p "$HYPR_DIR/omarchy-vr"
install -m 0644 "$REPO_DIR/hypr/monitors-vr.lua" "$HYPR_DIR/omarchy-vr/monitors-vr.lua"
install -m 0644 "$REPO_DIR/hypr/bindings-vr.lua" "$HYPR_DIR/omarchy-vr/bindings-vr.lua"

append_require_once() {
  local target="$1" mod="$2"
  local line="pcall(require, \"$mod\")"
  touch "$target"
  if ! grep -Fq "$mod" "$target"; then
    printf '\n-- Omarchy VR (added by omarchy-vr/install.sh)\n%s\n' "$line" >>"$target"
  fi
}

append_require_once "$HYPR_DIR/monitors.lua" "omarchy-vr.monitors-vr"
append_require_once "$HYPR_DIR/bindings.lua" "omarchy-vr.bindings-vr"

if command -v hyprctl >/dev/null 2>&1 && [[ -n ${HYPRLAND_INSTANCE_SIGNATURE:-} ]]; then
  hyprctl reload >/dev/null 2>&1 || true
  errs=$(hyprctl configerrors 2>/dev/null | tr -d '[:space:]' || true)
  if [[ -n $errs ]]; then
    echo "WARNING: hyprctl configerrors reported:" >&2
    hyprctl configerrors >&2
  fi
fi

echo "==> Installing systemd user services (encoder=$ENCODER)"
sed "s/--encoder sw/--encoder $ENCODER/" "$REPO_DIR/systemd/emersia-daemon.service" \
  >"$SYSTEMD_DIR/emersia-daemon.service"
install -m 0644 "$REPO_DIR/systemd/omarchy-vr-presence.service" "$SYSTEMD_DIR/omarchy-vr-presence.service"
systemctl --user daemon-reload
systemctl --user enable --now emersia-daemon.service omarchy-vr-presence.service

echo
echo "Done! Next steps:"
echo "  1. Plug in your Quest 3 via USB-C (with USB debugging enabled) and run:"
echo "       omarchy-vr-ctl pair-usb"
echo "     (or open the Quest VR icon in the Omarchy top bar -> Open VR TUI)"
echo "  2. Put on your Quest 3 and open Emersia — 3 curved screens + VR audio unfold automatically."
