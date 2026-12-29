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

echo "=== 7. Bitrate drop-in, 4K Quest capture & media pull ==="
CFG_HOME="$TMP/cfg"
STATE_HOME="$TMP/state"
MEDIA_OUT="$TMP/media"
ADB_LOG="$TMP/adb.log"
SYS_LOG="$TMP/sys.log"
mkdir -p "$CFG_HOME/systemd/user" "$STATE_HOME/omarchy-vr" "$MEDIA_OUT"
cat >"$CFG_HOME/systemd/user/emersia-daemon.service" <<'EOF'
[Service]
ExecStart=%h/.local/bin/emersia-daemon serve --stream-port 47800 --encoder vaapi --bitrate 10M
EOF

cat >"$MOCK_BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "${MOCK_SYS_LOG:-$MOCK_LOG}"
exit 0
EOF
cat >"$MOCK_BIN/adb" <<'EOF'
#!/usr/bin/env bash
echo "adb $*" >> "$MOCK_ADB_LOG"
# Strip leading -s <serial>
if [[ "${1:-}" == "-s" ]]; then shift 2; fi
case "${1:-}" in
  devices)
    printf 'List of devices attached\nMOCKQUEST123\tdevice\n'
    ;;
  shell)
    shift
    case "$*" in
      "setprop "*) exit 0 ;;
      "getprop debug.oculus.capture.width")   echo "3840" ;;
      "getprop debug.oculus.capture.height")  echo "2160" ;;
      "getprop debug.oculus.capture.bitrate") echo "40000000" ;;
      "ip -4 -o addr show wlan0")             echo "4: wlan0 inet 10.0.0.42/24 brd 10.0.0.255 scope global wlan0" ;;
      "ls -1 '/sdcard/Oculus/Screenshots'"*)
        printf 'org.emersia.client-20260101-120000.jpg\nother.game-20260101-120001.jpg\n'
        ;;
      "ls -1 '/sdcard/Oculus/VideoShots'"*)
        printf 'org.emersia.client-20260101-120002-0.mp4\n'
        ;;
    esac
    ;;
  pull)
    dst="$3"
    printf 'mock-media-bytes\n' >"$dst"
    ;;
  tcpip)
    exit 0
    ;;
esac
EOF
chmod +x "$MOCK_BIN/systemctl" "$MOCK_BIN/adb"

got_rate=$(XDG_CONFIG_HOME="$CFG_HOME" "$VR_DIR/bin/omarchy-vr-ctl" bitrate)
assert_eq "initial bitrate read from unit" "$got_rate" "10M"

if XDG_CONFIG_HOME="$CFG_HOME" "$VR_DIR/bin/omarchy-vr-ctl" bitrate "bogus" 2>/dev/null; then
  bad "invalid bitrate should be rejected"
else
  ok "invalid bitrate rejected"
fi

PATH="$MOCK_BIN:$PATH" MOCK_SYS_LOG="$SYS_LOG" XDG_CONFIG_HOME="$CFG_HOME" \
  "$VR_DIR/bin/omarchy-vr-ctl" bitrate 30m >/dev/null
DROPIN="$CFG_HOME/systemd/user/emersia-daemon.service.d/quality.conf"
[[ -f $DROPIN ]] && ok "bitrate writes quality.conf drop-in" || bad "missing quality.conf drop-in"
grep -q -- '--encoder vaapi --bitrate 30M' "$DROPIN" && ok "drop-in preserves encoder & uppercases 30M" || bad "drop-in contents unexpected"
grep -q 'systemctl --user daemon-reload' "$SYS_LOG"  && ok "bitrate triggers daemon-reload" || bad "missing daemon-reload"
grep -q 'systemctl --user restart emersia-daemon.service' "$SYS_LOG" && ok "bitrate restarts active daemon" || bad "missing daemon restart"
got_rate=$(XDG_CONFIG_HOME="$CFG_HOME" "$VR_DIR/bin/omarchy-vr-ctl" bitrate)
assert_eq "bitrate reflects drop-in override" "$got_rate" "30M"
st_rate=$(PATH="$MOCK_BIN:$PATH" MOCK_SYS_LOG="$SYS_LOG" XDG_CONFIG_HOME="$CFG_HOME" EMERSIA_BIN="$MOCK_BIN/emersia-bad" \
  "$VR_DIR/bin/omarchy-vr-ctl" status --json | jq -r '.bitrate')
assert_eq "status --json exposes bitrate" "$st_rate" "30M"

PATH="$MOCK_BIN:$PATH" MOCK_ADB_LOG="$ADB_LOG" XDG_STATE_HOME="$STATE_HOME" \
  "$VR_DIR/bin/omarchy-vr-ctl" quest-4k-capture >/dev/null
grep -q 'setprop debug.oculus.capture.width 3840' "$ADB_LOG"     && ok "quest-4k-capture sets width 3840" || bad "missing width prop"
grep -q 'setprop debug.oculus.capture.height 2160' "$ADB_LOG"    && ok "quest-4k-capture sets height 2160" || bad "missing height prop"
grep -q 'setprop debug.oculus.capture.bitrate 40000000' "$ADB_LOG" && ok "quest-4k-capture sets bitrate 40000000" || bad "missing bitrate prop"
grep -q 'tcpip 5555' "$ADB_LOG"                                  && ok "quest-4k-capture enables wireless adb over USB" || bad "missing tcpip 5555"
assert_eq "quest-4k-capture refreshes saved quest-ip" "$(cat "$STATE_HOME/omarchy-vr/quest-ip")" "10.0.0.42"

out1=$(PATH="$MOCK_BIN:$PATH" MOCK_ADB_LOG="$ADB_LOG" XDG_STATE_HOME="$STATE_HOME" OMARCHY_VR_MEDIA_DIR="$MEDIA_OUT" \
  "$VR_DIR/bin/omarchy-vr-ctl" pull-media)
[[ -s "$MEDIA_OUT/quest-vr-20260101-120000.jpg" ]]   && ok "pull-media pulls emersia screenshot" || bad "missing pulled jpg"
[[ -s "$MEDIA_OUT/quest-vr-20260101-120002-0.mp4" ]] && ok "pull-media pulls emersia video" || bad "missing pulled mp4"
[[ ! -e "$MEDIA_OUT/other.game-20260101-120001.jpg" ]] && ok "pull-media skips non-emersia files by default" || bad "pulled unrelated game screenshot"
grep -q 'Pulled 2 new file(s), skipped 0 existing' <<<"$out1" && ok "pull-media reports initial counts" || bad "wrong pull counts: $out1"

out2=$(PATH="$MOCK_BIN:$PATH" MOCK_ADB_LOG="$ADB_LOG" XDG_STATE_HOME="$STATE_HOME" OMARCHY_VR_MEDIA_DIR="$MEDIA_OUT" \
  "$VR_DIR/bin/omarchy-vr-ctl" pull-media)
grep -q 'Pulled 0 new file(s), skipped 2 existing' <<<"$out2" && ok "pull-media skips already-downloaded files" || bad "idempotent skip failed: $out2"

PATH="$MOCK_BIN:$PATH" MOCK_ADB_LOG="$ADB_LOG" XDG_STATE_HOME="$STATE_HOME" OMARCHY_VR_MEDIA_DIR="$MEDIA_OUT" \
  "$VR_DIR/bin/omarchy-vr-ctl" pull-media --all >/dev/null
[[ -s "$MEDIA_OUT/other.game-20260101-120001.jpg" ]] && ok "pull-media --all includes non-emersia files" || bad "--all missed other.game screenshot"

echo "=== 8. Hyprland Lua syntax & double-tap SUPER+SHIFT+arrow tests ==="
if command -v luac >/dev/null 2>&1; then
  for lf in hypr/bindings-vr.lua hypr/monitors-vr.lua; do
    if luac -p "$VR_DIR/$lf"; then ok "luac -p $lf"; else bad "luac -p $lf"; fi
  done
fi
if command -v lua >/dev/null 2>&1; then
  if lua - "$VR_DIR/hypr/bindings-vr.lua" <<'LUA'
local path = arg[1]
local binds, log, timers = {}, {}, {}
local active_win = nil
local ws_windows = {}
local monitors_by_dir = {}

hl = {
  get_monitor = function(name) return monitors_by_dir[name] end,
  get_active_monitor = function() return { name = "VR-CENTER" } end,
  get_active_window = function() return active_win end,
  get_workspace = function() return nil end,
  get_workspace_windows = function() return ws_windows end,
  dispatch = function(cmd) log[#log + 1] = cmd end,
  timer = function(fn, opts) timers[#timers + 1] = { fn = fn, opts = opts } end,
  dsp = {
    window = {
      swap = function(t) return "swap:" .. t.direction end,
      move = function(t) return "winmove:" .. (t.workspace or t.monitor or "") end,
    },
    workspace = { move = function(t) return "wsmove:" .. t.monitor end },
    focus = function(t) return "focus:" .. (t.monitor or t.workspace or "") end,
  },
}
o = {
  rebind = function(key, _desc, fn) binds[key] = fn end,
  workspaces = {
    workspace_id = function(_m, slot) return 20 + slot end,
    focus = function() return function() end end,
    move_window = function() return function() end end,
    move_window_to_monitor = function(dir)
      return function() log[#log + 1] = "move_mon:" .. dir end
    end,
  },
}

dofile(path)
local function reset() log = {}; timers = {} end
local function flush_timers()
  local copy = timers; timers = {}
  for _, t in ipairs(copy) do t.fn() end
end

local winA = { address = "0xA", floating = false, fullscreen = 0, workspace = { id = 21 }, at = { x = 0, y = 0 }, size = { x = 900, y = 1000 } }
local winB = { address = "0xB", floating = false, fullscreen = 0, workspace = { id = 21 }, at = { x = 920, y = 0 }, size = { x = 900, y = 1000 } }
local winF = { address = "0xF", floating = true,  fullscreen = 0, workspace = { id = 21 }, at = { x = 100, y = 100 }, size = { x = 800, y = 600 } }

-- 1. Single tap with tiled neighbor on same workspace -> swaps immediately, no monitor move
monitors_by_dir = { l = { name = "VR-LEFT" }, r = { name = "VR-RIGHT" } }
ws_windows = { winA, winB }
active_win = winB
reset()
binds["SUPER + SHIFT + LEFT"]()
assert(#log == 1 and log[1] == "swap:l", "expected in-workspace swap:l")

-- 2. Second rapid tap -> moves window to left monitor
binds["SUPER + SHIFT + LEFT"]()
assert(#log == 2 and log[2] == "move_mon:l", "expected move_mon:l on double-tap")

-- 3. Single tap at outer edge of monitor -> stops at edge (does NOT cross-swap)
active_win = winA
reset()
binds["SUPER + SHIFT + LEFT"]()
assert(#log == 0, "expected stop at edge on single tap, got " .. (#log))
-- Second rapid tap -> moves to left monitor
binds["SUPER + SHIFT + LEFT"]()
assert(#log == 1 and log[1] == "move_mon:l", "expected move_mon:l from edge double-tap")

-- 4. Timer expiry clears pending double-tap
reset()
binds["SUPER + SHIFT + LEFT"]()
flush_timers()
binds["SUPER + SHIFT + LEFT"]()
assert(#log == 0, "expected expired double-tap to stay at edge")

-- 5. Floating window double-tap -> moves across monitor
ws_windows = { winF }
active_win = winF
reset()
binds["SUPER + SHIFT + RIGHT"]()
assert(#log == 0, "floating single tap stays put")
binds["SUPER + SHIFT + RIGHT"]()
assert(#log == 1 and log[1] == "move_mon:r", "floating double-tap moves to right monitor")

-- 6. Single-screen mode (no monitor in direction) -> passes through to swap
monitors_by_dir = {}
ws_windows = { winA }
active_win = winA
reset()
binds["SUPER + SHIFT + LEFT"]()
assert(#log == 1 and log[1] == "swap:l", "single-monitor fallback should dispatch swap:l")
LUA
  then
    ok "double-tap SUPER+SHIFT+arrow state machine (6 scenarios)"
  else
    bad "double-tap SUPER+SHIFT+arrow Lua test failed"
  fi
fi

echo
echo "SUMMARY: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
