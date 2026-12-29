#!/usr/bin/env bash
# Uninstall omarchy-vr cleanly and restore laptop display + audio.
set -euo pipefail

INSTALL_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/omarchy-vr"
BIN_DIR="$HOME/.local/bin"
SYSTEMD_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
HYPR_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/hypr"
PLUGIN_ID="allanclempe.quest-vr"
PLUGIN_DST="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins/$PLUGIN_ID"

echo "==> Stopping services and restoring laptop display & audio"
systemctl --user disable --now omarchy-vr-presence.service emersia-daemon.service 2>/dev/null || true
if [[ -x $BIN_DIR/omarchy-vr-ctl ]]; then
  "$BIN_DIR/omarchy-vr-ctl" _restore 2>/dev/null || true
fi

echo "==> Removing systemd units, symlinks, plugin, and install directory"
rm -f \
  "$SYSTEMD_DIR/omarchy-vr-presence.service" \
  "$SYSTEMD_DIR/emersia-daemon.service" \
  "$SYSTEMD_DIR/emersia-daemon.service.d/quality.conf" \
  "$BIN_DIR/omarchy-vr-ctl" \
  "$BIN_DIR/omarchy-vr-tui"
rmdir "$SYSTEMD_DIR/emersia-daemon.service.d" 2>/dev/null || true
rm -rf "$PLUGIN_DST" "$HYPR_DIR/omarchy-vr" "$INSTALL_DIR"
systemctl --user daemon-reload 2>/dev/null || true

echo "==> Done. (Optional: remove the pcall(require, \"omarchy-vr.*\") lines from"
echo "    $HYPR_DIR/monitors.lua and $HYPR_DIR/bindings.lua, and ~/.local/bin/emersia*.)"
