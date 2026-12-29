#!/usr/bin/env bash
# Offline/mocked regression test suite for omarchy-vr.
set -euo pipefail

VR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0
FAIL=0

ok()  { echo "  PASS: $1"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL: $1"; FAIL=$((FAIL + 1)); }

assert_eq() {
  local label="$1" got="$2" want="$3"
  if [[ "$got" == "$want" ]]; then ok "$label"; else bad "$label (got '$got', want '$want')"; fi
}

echo "=== 1. Shell syntax checks ==="
for f in install.sh uninstall.sh bin/vr-presence-daemon.sh bin/omarchy-vr-ctl bin/omarchy-vr-tui bin/build-emersia-apk.sh; do
  if bash -n "$VR_DIR/$f"; then ok "bash -n $f"; else bad "bash -n $f"; fi
done
if sh -n "$VR_DIR/bin/android29-clang"; then ok "sh -n bin/android29-clang"; else bad "sh -n bin/android29-clang"; fi

echo "=== 2. Workspace block/slot math ==="
(
  OMARCHY_VR_SOURCE_ONLY=1
  source "$VR_DIR/bin/vr-presence-daemon.sh"
  for pair in "1:0" "10:0" "11:10" "21:20" "31:30"; do
    w=${pair%%:*}; want=${pair##*:}
    got=$(ws_block_base "$w")
    [[ $got == "$want" ]] || { echo "ws_block_base($w)=$got != $want" >&2; exit 1; }
  done
  for pair in "21:1" "22:2" "23:3" "30:10"; do
    w=${pair%%:*}; want=${pair##*:}
    got=$(ws_slot_in_block "$w")
    [[ $got == "$want" ]] || { echo "ws_slot_in_block($w)=$got != $want" >&2; exit 1; }
  done
) && ok "ws_block_base & ws_slot_in_block math" || bad "workspace math failed"

echo "=== 3. Mocked enter_vr / leave_vr window folding (4 | 1,2,3 | 5) ==="
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
MOCK_BIN="$TMP/bin"
mkdir -p "$MOCK_BIN"
LOG_FILE="$TMP/calls.log"
STATE_MONS="$TMP/mons.json"
STATE_CLIENTS="$TMP/clients.json"
STATE_WS_FILE="$TMP/workspaces"

cat >"$STATE_MONS" <<'JSON'
[{"id":0,"name":"eDP-1","focused":true,"activeWorkspace":{"id":1}}]
JSON
cat >"$STATE_CLIENTS" <<'JSON'
[
  {"address":"0x111","workspace":{"id":1},"monitor":0},
  {"address":"0x222","workspace":{"id":2},"monitor":0},
  {"address":"0x333","workspace":{"id":3},"monitor":0},
  {"address":"0x444","workspace":{"id":4},"monitor":0},
  {"address":"0x555","workspace":{"id":5},"monitor":0},
  {"address":"0x777","workspace":{"id":7},"monitor":0},
  {"address":"0x999","workspace":{"id":-98},"monitor":0}
]
JSON
cat >"$STATE_WS_FILE" <<'EOF'
0	eDP-1	eDP-1
1	VR-LEFT	VR-LEFT
2	VR-CENTER	VR-CENTER
3	VR-RIGHT	VR-RIGHT
EOF

cat >"$MOCK_BIN/hyprctl" <<'EOF'
#!/usr/bin/env bash
echo "hyprctl $*" >> "$MOCK_LOG"
case "$1" in
  monitors) cat "$MOCK_MONS" ;;
  clients)  cat "$MOCK_CLIENTS" ;;
  activeworkspace) echo '{"id":1}' ;;
  output)
    if [[ $2 == "create" && $3 == "headless" ]]; then
      name="$4"
      jq --arg n "$name" '. + [{"id":(.|length),"name":$n,"focused":false,"activeWorkspace":{"id":((.|length)*10+1)}}]' "$MOCK_MONS" >"$MOCK_MONS.tmp" && mv "$MOCK_MONS.tmp" "$MOCK_MONS"
    elif [[ $2 == "remove" ]]; then
      name="$3"
      jq --arg n "$name" '[.[] | select(.name != $n)]' "$MOCK_MONS" >"$MOCK_MONS.tmp" && mv "$MOCK_MONS.tmp" "$MOCK_MONS"
    fi
    ;;
esac
EOF
cat >"$MOCK_BIN/omarchy" <<'EOF'
#!/usr/bin/env bash
echo "omarchy $*" >> "$MOCK_LOG"
if [[ "$*" == "hyprland monitor internal off" ]]; then
  jq '[.[] | select(.name != "eDP-1")]' "$MOCK_MONS" >"$MOCK_MONS.tmp" && mv "$MOCK_MONS.tmp" "$MOCK_MONS"
  cat >"$MOCK_CLIENTS" <<'JSON'
[
  {"address":"0x111","workspace":{"id":21},"monitor":2},
  {"address":"0x222","workspace":{"id":22},"monitor":2},
  {"address":"0x333","workspace":{"id":23},"monitor":2},
  {"address":"0x444","workspace":{"id":11},"monitor":1},
  {"address":"0x555","workspace":{"id":31},"monitor":3},
  {"address":"0x777","workspace":{"id":27},"monitor":2},
  {"address":"0x999","workspace":{"id":-98},"monitor":2}
]
JSON
elif [[ "$*" == "hyprland monitor internal on" ]]; then
  jq '. + [{"id":0,"name":"eDP-1","focused":true,"activeWorkspace":{"id":1}}]' "$MOCK_MONS" >"$MOCK_MONS.tmp" && mv "$MOCK_MONS.tmp" "$MOCK_MONS"
fi
EOF
cat >"$MOCK_BIN/emersia" <<'EOF'
#!/usr/bin/env bash
echo "emersia $*" >> "$MOCK_LOG"
[[ "$1" == "screens" ]] && printf 'VR-LEFT 1920x1080\nVR-CENTER 1920x1080\nVR-RIGHT 1920x1080\n'
exit 0
EOF
cat >"$MOCK_BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$MOCK_LOG"
exit 0
EOF
cat >"$MOCK_BIN/systemd-run" <<'EOF'
#!/usr/bin/env bash
echo "systemd-run $*" >> "$MOCK_LOG"
exit 0
EOF
cat >"$MOCK_BIN/sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$MOCK_BIN"/*

(
  export PATH="$MOCK_BIN:$PATH"
  export MOCK_LOG="$LOG_FILE"
  export MOCK_MONS="$STATE_MONS"
  export MOCK_CLIENTS="$STATE_CLIENTS"
  export EMERSIA_BIN="$MOCK_BIN/emersia"
  OMARCHY_VR_SOURCE_ONLY=1
  source "$VR_DIR/bin/vr-presence-daemon.sh"
  WS_STATE_FILE="$STATE_WS_FILE"
  MON_SETTINGS_FILE="$TMP/nonexistent-settings"
  VR_AUDIO_STATE_FILE="$TMP/nonexistent-audio"
  enter_vr
  leave_vr
) 2>/dev/null

grep -q 'hyprctl output create headless VR-LEFT' "$LOG_FILE"   && ok "enter_vr creates VR-LEFT"   || bad "missing VR-LEFT create"
grep -q 'hyprctl output create headless VR-CENTER' "$LOG_FILE" && ok "enter_vr creates VR-CENTER" || bad "missing VR-CENTER create"
grep -q 'hyprctl output create headless VR-RIGHT' "$LOG_FILE"  && ok "enter_vr creates VR-RIGHT"  || bad "missing VR-RIGHT create"
grep -q 'omarchy hyprland monitor internal off' "$LOG_FILE"    && ok "enter_vr turns off laptop display" || bad "laptop display not turned off"
grep -q 'workspace = "21".*address:0x111' "$LOG_FILE"          && ok "WS 1 -> VR-CENTER slot 1 (21)" || bad "WS 1 not mapped"
grep -q 'workspace = "22".*address:0x222' "$LOG_FILE"          && ok "WS 2 -> VR-CENTER slot 2 (22)" || bad "WS 2 not mapped"
grep -q 'workspace = "23".*address:0x333' "$LOG_FILE"          && ok "WS 3 -> VR-CENTER slot 3 (23)" || bad "WS 3 not mapped"
grep -q 'workspace = "11".*address:0x444' "$LOG_FILE"          && ok "WS 4 -> VR-LEFT (11)"          || bad "WS 4 not mapped"
grep -q 'workspace = "31".*address:0x555' "$LOG_FILE"          && ok "WS 5 -> VR-RIGHT (31)"         || bad "WS 5 not mapped"
grep -q 'systemd-run --user --collect --unit=omarchy-vr-monitor-border.service' "$LOG_FILE" && ok "enter_vr starts highlight border" || bad "border not started"
grep -q 'systemd-run --user --collect --unit=omarchy-vr-inhibit.service' "$LOG_FILE" && ok "enter_vr starts lid/idle inhibitor" || bad "inhibitor not started"
grep -q 'emersia --fps 60 start VR-LEFT VR-CENTER VR-RIGHT' "$LOG_FILE" && ok "streams Left, Center, Right in order" || bad "wrong stream order"
grep -q 'emersia stop' "$LOG_FILE"                             && ok "leave_vr stops encoding" || bad "leave_vr did not stop emersia"
grep -q 'systemctl --user stop omarchy-vr-monitor-border.service' "$LOG_FILE" && ok "leave_vr stops highlight border" || bad "border not stopped"
grep -q 'systemctl --user stop omarchy-vr-inhibit.service' "$LOG_FILE" && ok "leave_vr stops lid/idle inhibitor" || bad "inhibitor not stopped"
grep -q 'omarchy hyprland monitor internal on' "$LOG_FILE"     && ok "leave_vr restores laptop display" || bad "laptop display not restored"
grep -q 'workspace = "1".*address:0x111' "$LOG_FILE"           && ok "VR-CENTER slot 1 -> WS 1" || bad "WS 1 not restored"
grep -q 'workspace = "2".*address:0x222' "$LOG_FILE"           && ok "VR-CENTER slot 2 -> WS 2" || bad "WS 2 not restored"
grep -q 'workspace = "3".*address:0x333' "$LOG_FILE"           && ok "VR-CENTER slot 3 -> WS 3" || bad "WS 3 not restored"
grep -q 'workspace = "4".*address:0x444' "$LOG_FILE"           && ok "VR-LEFT -> WS 4"          || bad "WS 4 not restored"
grep -q 'workspace = "5".*address:0x555' "$LOG_FILE"           && ok "VR-RIGHT -> WS 5"         || bad "WS 5 not restored"
grep -q 'workspace = "7".*address:0x777' "$LOG_FILE"           && ok "WS 7 preserved across unfold/fold" || bad "WS 7 not preserved"
! grep -q 'address:0x999' "$LOG_FILE"                          && ok "special workspace (-98) untouched" || bad "special workspace was clobbered"

echo "=== 4. Monitor-overlap sanitizer ==="
SETTINGS_TMP="$TMP/settings"
printf '\t0x0\t2\t\tApple Computer Inc Apple Panel 6d9e0e42\n\t0x0\t1\t\tVR-LEFT\n\t1920x0\t1.25\t\tVR-CENTER\n\t3456x0\t1\t\tVR-RIGHT\n\t1512x0\t1\t\tVR-1\n' >"$SETTINGS_TMP"
(
  OMARCHY_VR_SOURCE_ONLY=1
  source "$VR_DIR/bin/vr-presence-daemon.sh"
  MON_SETTINGS_FILE="$SETTINGS_TMP"
  sanitize_vr_monitor_positions
)
! grep -q $'\tVR-1$' "$SETTINGS_TMP"                                  && ok "sanitize drops legacy VR-1" || bad "legacy VR-1 still present"
grep -q $'^\t0x0\t2\t\tApple Computer Inc Apple Panel 6d9e0e42$' "$SETTINGS_TMP" && ok "sanitize preserves eDP-1 position & scale" || bad "eDP-1 entry mangled"
grep -q $'^\t\t1.25\t\tVR-CENTER$' "$SETTINGS_TMP"                   && ok "sanitize clears VR-CENTER pos while preserving scale 1.25" || bad "VR-CENTER wrong"
grep -q $'^\t\t1\t\tVR-LEFT$' "$SETTINGS_TMP"                        && ok "sanitize clears VR-LEFT 0x0 overlap position" || bad "VR-LEFT pos not cleared"
grep -q $'^\t\t1\t\tVR-RIGHT$' "$SETTINGS_TMP"                       && ok "sanitize clears VR-RIGHT position" || bad "VR-RIGHT pos not cleared"

echo "=== 5. VR audio routing (virtual stereo sink + safe filter-chain skip + restore) ==="
AUDIO_LOG="$TMP/audio.log"
AUDIO_STATE="$TMP/audio-state"
cat >"$MOCK_BIN/pactl" <<'EOF'
#!/usr/bin/env bash
echo "pactl $*" >> "$MOCK_AUDIO_LOG"
case "$1" in
  get-default-sink) echo "sgv2.voicing.j714" ;;
  list)
    case "$2 $3" in
      "short sinks")
        echo "46	sgv2.voicing.j714	PipeWire	float32le 8ch 48000Hz	IDLE"
        [[ -f "$MOCK_AUDIO_LOG.loaded" ]] && echo "99	quest_vr_audio	PipeWire	float32le 2ch 48000Hz	IDLE"
        ;;
      "short sink-inputs")
        echo "45	4294967295	-	PipeWire	float32le 6ch 48000Hz"
        echo "47	4294967295	-	PipeWire	float32le 6ch 48000Hz"
        if [[ -f "$MOCK_AUDIO_LOG.loaded" ]]; then
          echo "123	99	88	PipeWire	float32le 2ch 48000Hz"
        else
          echo "123	46	88	PipeWire	float32le 2ch 48000Hz"
        fi
        ;;
      "source-outputs ")
        cat <<'SO'
Source Output #275
	Driver: PipeWire
	Source: 46
		application.name = "Lavf63.16.100"
SO
        ;;
      "short modules")
        [[ -f "$MOCK_AUDIO_LOG.loaded" ]] && echo "777	module-null-sink	sink_name=quest_vr_audio channels=2"
        ;;
    esac
    ;;
  load-module)   touch "$MOCK_AUDIO_LOG.loaded"; echo "777" ;;
  unload-module) rm -f "$MOCK_AUDIO_LOG.loaded" ;;
esac
EOF
chmod +x "$MOCK_BIN/pactl"
(
  export PATH="$MOCK_BIN:$PATH"
  export MOCK_AUDIO_LOG="$AUDIO_LOG"
  OMARCHY_VR_SOURCE_ONLY=1
  source "$VR_DIR/bin/vr-presence-daemon.sh"
  VR_AUDIO_STATE_FILE="$AUDIO_STATE"
  enter_vr_audio
  leave_vr_audio
)
grep -q 'pactl load-module module-null-sink sink_name=quest_vr_audio' "$AUDIO_LOG" && ok "enter_vr_audio creates quest_vr_audio null sink" || bad "quest_vr_audio sink not loaded"
grep -q 'pactl set-default-sink quest_vr_audio' "$AUDIO_LOG"                      && ok "enter_vr_audio sets default sink to quest_vr_audio" || bad "default sink not switched"
grep -q 'pactl move-sink-input 123 quest_vr_audio' "$AUDIO_LOG"                   && ok "enter_vr_audio moves active app stream (123)" || bad "app stream not moved"
! grep -q 'pactl move-sink-input 45 ' "$AUDIO_LOG"                                && ok "enter_vr_audio skips speaker-protection link (45)" || bad "touched link 45"
! grep -q 'pactl move-sink-input 47 ' "$AUDIO_LOG"                                && ok "enter_vr_audio skips speaker-voicing link (47)" || bad "touched link 47"
grep -q 'pactl move-source-output 275 quest_vr_audio.monitor' "$AUDIO_LOG"        && ok "enter_vr_audio re-points running Emersia ffmpeg" || bad "did not re-point ffmpeg"
grep -q 'pactl set-default-sink sgv2.voicing.j714' "$AUDIO_LOG"                   && ok "leave_vr_audio restores MacBook speakers" || bad "did not restore speakers"
grep -q 'pactl move-sink-input 123 sgv2.voicing.j714' "$AUDIO_LOG"                && ok "leave_vr_audio moves app stream back" || bad "did not move app stream back"
grep -q 'pactl unload-module 777' "$AUDIO_LOG"                                    && ok "leave_vr_audio unloads quest_vr_audio" || bad "did not unload null sink"

echo "=== 6. Plugin safety, CTL tolerance & border VR-only guard ==="
cat >"$MOCK_BIN/emersia-bad" <<'EOF'
#!/usr/bin/env bash
echo "not-json-garbage"
EOF
chmod +x "$MOCK_BIN/emersia-bad"
if EMERSIA_BIN="$MOCK_BIN/emersia-bad" "$VR_DIR/bin/omarchy-vr-ctl" status --json | jq -e '.state' >/dev/null 2>&1; then
  ok "omarchy-vr-ctl tolerates non-JSON emersia output"
else
  bad "omarchy-vr-ctl crashed on non-JSON output"
fi
grep -q 'startsWith("VR-")' "$VR_DIR/monitor-border/shell.qml" && ok "border only highlights VR-* monitors" || bad "border missing VR-* guard"
QML="$VR_DIR/omarchy-plugin/allanclempe.quest-vr/BarWidget.qml"
grep -q 'textFormat: Text.PlainText' "$QML" && ok "BarWidget.qml enforces Text.PlainText" || bad "Missing Text.PlainText"
grep -q 'sanitizeText' "$QML"               && ok "BarWidget.qml sanitizes dynamic text"  || bad "Missing sanitizeText"
if command -v omarchy >/dev/null 2>&1; then
  if omarchy plugin validate "$VR_DIR/omarchy-plugin/allanclempe.quest-vr"; then
    ok "omarchy plugin validate allanclempe.quest-vr"
  else
    bad "omarchy plugin validate failed"
  fi
fi

echo
echo "SUMMARY: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
