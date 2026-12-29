#!/usr/bin/env bash
# Auto-unfold Hyprland Workspaces onto 3 curved Quest VR monitors when the
# headset is worn, and fold them cleanly back onto the laptop display (eDP-1)
# when the headset is taken off or disconnected.
#
# Fixed PoC layout:
#   VR-LEFT   (Left)   <- Workspace 4
#   VR-CENTER (Center) <- Workspaces 1, 2, 3
#   VR-RIGHT  (Right)  <- Workspace 5
#   (Workspaces 6..10 and special workspaces are preserved cleanly.)
#
# Active-monitor highlight border runs ONLY while the headset is worn.
set -euo pipefail

EMERSIA="${EMERSIA_BIN:-$HOME/.local/bin/emersia}"
VR_DIR="${OMARCHY_VR_DIR:-$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)}"
BORDER_DIR="$VR_DIR/monitor-border"
BORDER_UNIT="omarchy-vr-monitor-border.service"
INHIBIT_UNIT="omarchy-vr-inhibit.service"
WS_STATE_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/monitors/workspaces"
MON_SETTINGS_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/monitors/settings"
VR_AUDIO_SINK="quest_vr_audio"
VR_AUDIO_DESC='Quest\ 3\ VR\ Audio'
VR_AUDIO_STATE_FILE="${XDG_RUNTIME_DIR:-/tmp}/omarchy-vr-audio-state"
ENTER_CONFIRM_TICKS=2      # 2 * 0.5s = 1.0s stable on-head before unfolding
DISCONNECT_GRACE_TICKS=8   # 8 * 0.5s = 4.0s debounce after lifting headset off

vr_active=0
worn_ticks=0
zero_ticks=0
stalled_ticks=0
stopping=0
declare -A SAVED_EXTRA_WS=()

log() {
  printf '[vr-presence] %s\n' "$*" >&2
}

has_monitor() {
  hyprctl monitors -j 2>/dev/null | jq -e --arg m "$1" 'any(.[]; .name == $m)' >/dev/null 2>&1
}

monitor_active_ws() {
  hyprctl monitors -j 2>/dev/null | jq -r --arg m "$1" '.[] | select(.name == $m) | .activeWorkspace.id // empty' 2>/dev/null | head -n 1
}

monitor_id_of() {
  hyprctl monitors -j 2>/dev/null | jq -r --arg m "$1" '.[] | select(.name == $m) | .id // empty' 2>/dev/null | head -n 1
}

ws_block_base() {
  local ws="$1"
  echo $(( ((ws - 1) / 10) * 10 ))
}

ws_slot_in_block() {
  local ws="$1"
  echo $(( ((ws - 1) % 10) + 1 ))
}

# Read a VR monitor's assigned block base (block*10) from Omarchy's state file,
# falling back to its activeWorkspace block if > 0.
monitor_block_base() {
  local mon="$1" block="" ws=""
  if [[ -r $WS_STATE_FILE ]]; then
    block=$(awk -F'\t' -v m="$mon" '$2 == m {print $1; exit}' "$WS_STATE_FILE" 2>/dev/null || true)
  fi
  if [[ $block =~ ^[0-9]+$ ]] && (( block > 0 )); then
    echo $(( block * 10 ))
    return 0
  fi
  ws=$(monitor_active_ws "$mon")
  if [[ $ws =~ ^[0-9]+$ ]] && (( ws > 10 )); then
    ws_block_base "$ws"
    return 0
  fi
  echo ""
}

headset_worn() {
  local val
  val=$("$EMERSIA" status --json 2>/dev/null \
    | jq -r 'if (.headset_worn == true and (.connected_devices // 0) > 0) then 1 else 0 end' 2>/dev/null \
    | head -n 1 || true)
  [[ $val == "1" ]] && echo 1 || echo 0
}

stream_is_active() {
  local val
  val=$("$EMERSIA" status --json 2>/dev/null \
    | jq -r 'if .streaming == true then 1 else 0 end' 2>/dev/null \
    | head -n 1 || true)
  [[ $val == "1" ]] && echo 1 || echo 0
}

# Map current focus back to canonical laptop workspace 1..5
focused_canonical_ws() {
  local mon ws slot
  mon=$(hyprctl monitors -j 2>/dev/null | jq -r '.[] | select(.focused == true) | .name // ""' 2>/dev/null || true)
  ws=$(hyprctl activeworkspace -j 2>/dev/null | jq -r '.id // 1' 2>/dev/null || echo 1)
  case "$mon" in
    VR-LEFT)  echo 4; return ;;
    VR-RIGHT) echo 5; return ;;
    VR-CENTER)
      if [[ $ws =~ ^[0-9]+$ ]] && (( ws > 0 )); then
        slot=$(ws_slot_in_block "$ws")
        case "$slot" in
          1|2|3) echo "$slot"; return ;;
        esac
      fi
      echo 1
      return
      ;;
  esac
  case "$ws" in
    1|2|3|4|5) echo "$ws" ;;
    *) echo 1 ;;
  esac
}

move_window_to_ws() {
  local addr="$1" ws="$2" mon="${3:-}"
  hyprctl dispatch "hl.dsp.window.move({ workspace = \"$ws\", follow = false, window = \"address:$addr\" })" >/dev/null 2>&1 || true
  if [[ -n $mon ]]; then
    hyprctl dispatch "hl.dsp.workspace.move({ workspace = \"$ws\", monitor = \"$mon\" })" >/dev/null 2>&1 || true
  fi
}

start_inhibit() {
  systemctl --user stop "$INHIBIT_UNIT" 2>/dev/null || true
  systemctl --user reset-failed "$INHIBIT_UNIT" 2>/dev/null || true
  systemd-run --user --collect --unit="$INHIBIT_UNIT" \
    --property=PartOf=graphical-session.target \
    /usr/bin/systemd-inhibit --what=handle-lid-switch:idle:sleep --why="Quest VR active" \
    /usr/bin/sleep infinity >/dev/null 2>&1 || true
}

stop_inhibit() {
  systemctl --user stop "$INHIBIT_UNIT" 2>/dev/null || true
  systemctl --user reset-failed "$INHIBIT_UNIT" 2>/dev/null || true
}

start_border() {
  systemctl --user stop "$BORDER_UNIT" 2>/dev/null || true
  systemctl --user reset-failed "$BORDER_UNIT" 2>/dev/null || true
  systemd-run --user --collect --unit="$BORDER_UNIT" \
    --property=PartOf=graphical-session.target \
    --property=PassEnvironment=WAYLAND_DISPLAY \
    --property=PassEnvironment=XDG_RUNTIME_DIR \
    --property=PassEnvironment=HYPRLAND_INSTANCE_SIGNATURE \
    /usr/bin/quickshell -p "$BORDER_DIR" >/dev/null 2>&1 || true
}

stop_border() {
  systemctl --user stop "$BORDER_UNIT" 2>/dev/null || true
  systemctl --user reset-failed "$BORDER_UNIT" 2>/dev/null || true
}

# Route desktop audio exclusively to a dedicated 48 kHz stereo virtual sink
# while the Quest 3 is worn so Mac speakers stay silent and Emersia's
# @DEFAULT_MONITOR@ captures clean full-scale stereo PCM.
enter_vr_audio() {
  command -v pactl >/dev/null 2>&1 || return 0

  local prev_sink="" mod_id="" cur_sink=""
  if [[ -r $VR_AUDIO_STATE_FILE ]]; then
    prev_sink=$(awk -F= '$1=="prev_sink"{print substr($0,index($0,"=")+1); exit}' "$VR_AUDIO_STATE_FILE" 2>/dev/null || true)
    mod_id=$(awk -F= '$1=="module_id"{print substr($0,index($0,"=")+1); exit}' "$VR_AUDIO_STATE_FILE" 2>/dev/null || true)
  fi

  cur_sink=$(pactl get-default-sink 2>/dev/null || true)
  if [[ -n $cur_sink && $cur_sink != "$VR_AUDIO_SINK" ]]; then
    prev_sink="$cur_sink"
  fi

  if ! pactl list short sinks 2>/dev/null | awk '{print $2}' | grep -Fxq "$VR_AUDIO_SINK"; then
    mod_id=$(pactl load-module module-null-sink \
      "sink_name=$VR_AUDIO_SINK" \
      "sink_properties=device.description=\"$VR_AUDIO_DESC\" device.icon_name=\"audio-headphones\"" \
      channels=2 channel_map=front-left,front-right rate=48000 2>/dev/null || true)
  fi

  local tmp
  tmp=$(mktemp "${VR_AUDIO_STATE_FILE}.XXXXXX" 2>/dev/null || true)
  if [[ -n $tmp ]]; then
    chmod 600 "$tmp" 2>/dev/null || true
    printf 'prev_sink=%s\nmodule_id=%s\n' "$prev_sink" "$mod_id" >"$tmp"
    mv "$tmp" "$VR_AUDIO_STATE_FILE"
  fi

  pactl set-sink-mute "$VR_AUDIO_SINK" 0 >/dev/null 2>&1 || true
  pactl set-sink-volume "$VR_AUDIO_SINK" 100% >/dev/null 2>&1 || true
  pactl set-default-sink "$VR_AUDIO_SINK" >/dev/null 2>&1 || true

  # Move real playback streams to the VR sink, skipping internal filter-chain
  # links (e.g. J714 speaker protection/voicing whose sink is 4294967295 / "-").
  local idx sink_id client_id
  while read -r idx sink_id client_id _; do
    [[ $idx =~ ^[0-9]+$ ]] || continue
    [[ $sink_id == "4294967295" || $client_id == "-" ]] && continue
    pactl move-sink-input "$idx" "$VR_AUDIO_SINK" >/dev/null 2>&1 || true
  done < <(pactl list short sink-inputs 2>/dev/null || true)

  # If Emersia's ffmpeg monitor stream is already running, re-point it immediately.
  local so_idx
  while read -r so_idx; do
    [[ $so_idx =~ ^[0-9]+$ ]] || continue
    pactl move-source-output "$so_idx" "${VR_AUDIO_SINK}.monitor" >/dev/null 2>&1 || true
  done < <(pactl list source-outputs 2>/dev/null | awk '
    /^Source Output #[0-9]+/ { id = substr($3, 2); match_lavf = 0 }
    /application\.name = "Lavf/ { match_lavf = 1 }
    match_lavf && id != "" { print id; id = ""; match_lavf = 0 }
  ')
}

leave_vr_audio() {
  command -v pactl >/dev/null 2>&1 || return 0

  local prev_sink="" mod_id="" restore_sink=""
  if [[ -r $VR_AUDIO_STATE_FILE ]]; then
    prev_sink=$(awk -F= '$1=="prev_sink"{print substr($0,index($0,"=")+1); exit}' "$VR_AUDIO_STATE_FILE" 2>/dev/null || true)
    mod_id=$(awk -F= '$1=="module_id"{print substr($0,index($0,"=")+1); exit}' "$VR_AUDIO_STATE_FILE" 2>/dev/null || true)
  fi

  local sinks_short
  sinks_short=$(pactl list short sinks 2>/dev/null || true)
  if [[ -n $prev_sink && $prev_sink != "$VR_AUDIO_SINK" ]] \
     && awk '{print $2}' <<<"$sinks_short" | grep -Fxq "$prev_sink"; then
    restore_sink="$prev_sink"
  else
    restore_sink=$(awk -v vr="$VR_AUDIO_SINK" '$2 != vr {print $2; exit}' <<<"$sinks_short")
  fi

  if [[ -n $restore_sink ]]; then
    pactl set-default-sink "$restore_sink" >/dev/null 2>&1 || true
    local vr_sink_id idx sink_id client_id
    vr_sink_id=$(awk -v vr="$VR_AUDIO_SINK" '$2 == vr {print $1; exit}' <<<"$sinks_short")
    while read -r idx sink_id client_id _; do
      [[ $idx =~ ^[0-9]+$ ]] || continue
      [[ $sink_id == "4294967295" || $client_id == "-" ]] && continue
      if [[ -z $vr_sink_id || $sink_id == "$vr_sink_id" ]]; then
        pactl move-sink-input "$idx" "$restore_sink" >/dev/null 2>&1 || true
      fi
    done < <(pactl list short sink-inputs 2>/dev/null || true)
  fi

  if [[ $mod_id =~ ^[0-9]+$ ]]; then
    pactl unload-module "$mod_id" >/dev/null 2>&1 || true
  fi
  local stale_id
  while read -r stale_id; do
    [[ $stale_id =~ ^[0-9]+$ ]] || continue
    pactl unload-module "$stale_id" >/dev/null 2>&1 || true
  done < <(pactl list short modules 2>/dev/null | awk -v vr="sink_name=$VR_AUDIO_SINK" '$2 == "module-null-sink" && index($0, vr) > 0 {print $1}')

  rm -f "$VR_AUDIO_STATE_FILE" 2>/dev/null || true
}

remove_any_vr_monitors() {
  for m in VR-RIGHT VR-CENTER VR-LEFT VR-3 VR-2 VR-1; do
    if has_monitor "$m"; then
      hyprctl output remove "$m" >/dev/null 2>&1 || true
    fi
  done
}

# Clear saved absolute positions for VR-* monitors in Omarchy's monitor settings
# while preserving user-chosen scales (e.g. VR-CENTER 1.25). Without this,
# changing a VR monitor's scale while eDP-1 is off saves VR-LEFT at 0x0, which
# collides with eDP-1 (0x0) and triggers Hyprland's monitor-overlap warning
# banners whenever the laptop panel turns back on.
sanitize_vr_monitor_positions() {
  [[ -f $MON_SETTINGS_FILE ]] || return 0
  local tmp
  tmp=$(mktemp "${MON_SETTINGS_FILE}.XXXXXX") || return 0
  awk -F'\t' -v OFS='\t' '
    $NF ~ /^VR-[123]$/ { next }
    $NF ~ /^VR-(LEFT|CENTER|RIGHT)$/ { $2 = "" }
    { print }
  ' "$MON_SETTINGS_FILE" >"$tmp"
  if ! cmp -s "$tmp" "$MON_SETTINGS_FILE"; then
    mv "$tmp" "$MON_SETTINGS_FILE"
  else
    rm -f "$tmp"
  fi
}

enter_vr() {
  sanitize_vr_monitor_positions
  local prev_ws clients_json
  prev_ws=$(focused_canonical_ws)

  # Snapshot regular windows (workspace.id > 0; never touch special workspaces)
  # BEFORE eDP-1 turns off and monitor-workspaces.lua renumbers them.
  clients_json=$(hyprctl clients -j 2>/dev/null || echo '[]')
  local ws1_addrs ws2_addrs ws3_addrs ws4_addrs ws5_addrs
  ws1_addrs=$(jq -r '.[] | select(.workspace.id == 1) | .address' <<<"$clients_json")
  ws2_addrs=$(jq -r '.[] | select(.workspace.id == 2) | .address' <<<"$clients_json")
  ws3_addrs=$(jq -r '.[] | select(.workspace.id == 3) | .address' <<<"$clients_json")
  ws4_addrs=$(jq -r '.[] | select(.workspace.id == 4) | .address' <<<"$clients_json")
  ws5_addrs=$(jq -r '.[] | select(.workspace.id == 5) | .address' <<<"$clients_json")

  # Remember any windows on WS 6..10 so leave_vr restores them untouched.
  SAVED_EXTRA_WS=()
  while IFS=$'\t' read -r addr wid; do
    [[ -z $addr ]] && continue
    SAVED_EXTRA_WS["$addr"]="$wid"
  done < <(jq -r '.[] | select(.workspace.id >= 6 and .workspace.id <= 10) | "\(.address)\t\(.workspace.id)"' <<<"$clients_json")

  log "Headset on head — unfolding WS 4 -> VR-LEFT, WS 1-3 -> VR-CENTER, WS 5 -> VR-RIGHT (was ws $prev_ws)"

  # Clean any stale legacy names, then create Left -> Center -> Right in exact order
  for old in VR-1 VR-2 VR-3; do
    has_monitor "$old" && hyprctl output remove "$old" >/dev/null 2>&1 || true
  done
  for m in VR-LEFT VR-CENTER VR-RIGHT; do
    if ! has_monitor "$m"; then
      hyprctl output create headless "$m" >/dev/null 2>&1 || true
    fi
  done

  # Wait for emersia-daemon's output refresh (up to 4s) to discover all 3 outputs
  local ready_screens=0
  for _ in $(seq 1 20); do
    ((stopping)) && { leave_vr; return 1; }
    local screens
    screens=$("$EMERSIA" screens 2>/dev/null || true)
    if grep -q 'VR-LEFT' <<<"$screens" && grep -q 'VR-CENTER' <<<"$screens" && grep -q 'VR-RIGHT' <<<"$screens"; then
      ready_screens=1
      break
    fi
    sleep 0.2
  done
  if (( ! ready_screens )); then
    log "emersia-daemon did not discover VR-LEFT/CENTER/RIGHT in time — aborting enter_vr"
    remove_any_vr_monitors
    return 1
  fi

  # Turn off internal laptop display so VR replaces (not extends) the desktop
  omarchy hyprland monitor internal off >/dev/null 2>&1 || true

  # Wait until monitor-workspaces.lua settles and each VR monitor owns a block (>10)
  local left_base="" center_base="" right_base=""
  for _ in $(seq 1 15); do
    ((stopping)) && { leave_vr; return 1; }
    left_base=$(monitor_block_base VR-LEFT)
    center_base=$(monitor_block_base VR-CENTER)
    right_base=$(monitor_block_base VR-RIGHT)
    if [[ -n $left_base && -n $center_base && -n $right_base ]] \
       && ! has_monitor eDP-1; then
      break
    fi
    sleep 0.2
  done

  # Fallback to activeWorkspace if state file wasn't populated (e.g., mocked tests)
  [[ -z $left_base ]]   && { local w; w=$(monitor_active_ws VR-LEFT);   [[ -n $w ]] && left_base=$(ws_block_base "$w"); }
  [[ -z $center_base ]] && { local w; w=$(monitor_active_ws VR-CENTER); [[ -n $w ]] && center_base=$(ws_block_base "$w"); }
  [[ -z $right_base ]]  && { local w; w=$(monitor_active_ws VR-RIGHT);  [[ -n $w ]] && right_base=$(ws_block_base "$w"); }

  local l1="" c1="" c2="" c3="" r1=""
  if [[ -n $center_base ]]; then
    c1=$((center_base + 1))
    c2=$((center_base + 2))
    c3=$((center_base + 3))
    for addr in $ws1_addrs; do move_window_to_ws "$addr" "$c1" "VR-CENTER"; done
    for addr in $ws2_addrs; do move_window_to_ws "$addr" "$c2" "VR-CENTER"; done
    for addr in $ws3_addrs; do move_window_to_ws "$addr" "$c3" "VR-CENTER"; done
  fi
  if [[ -n $left_base ]]; then
    l1=$((left_base + 1))
    for addr in $ws4_addrs; do move_window_to_ws "$addr" "$l1" "VR-LEFT"; done
  fi
  if [[ -n $right_base ]]; then
    r1=$((right_base + 1))
    for addr in $ws5_addrs; do move_window_to_ws "$addr" "$r1" "VR-RIGHT"; done
  fi

  # Focus the matching screen & slot for whichever workspace the user was on
  case "$prev_ws" in
    1|2|3)
      if [[ -n $center_base ]]; then
        hyprctl dispatch "hl.dsp.focus({ monitor = \"VR-CENTER\" })" >/dev/null 2>&1 || true
        hyprctl dispatch "hl.dsp.focus({ workspace = \"$((center_base + prev_ws))\" })" >/dev/null 2>&1 || true
      fi
      ;;
    4)
      hyprctl dispatch "hl.dsp.focus({ monitor = \"VR-LEFT\" })" >/dev/null 2>&1 || true
      [[ -n $l1 ]] && hyprctl dispatch "hl.dsp.focus({ workspace = \"$l1\" })" >/dev/null 2>&1 || true
      ;;
    5)
      hyprctl dispatch "hl.dsp.focus({ monitor = \"VR-RIGHT\" })" >/dev/null 2>&1 || true
      [[ -n $r1 ]] && hyprctl dispatch "hl.dsp.focus({ workspace = \"$r1\" })" >/dev/null 2>&1 || true
      ;;
  esac

  # Route desktop audio to the dedicated Quest VR sink BEFORE starting Emersia
  # so ffmpeg's @DEFAULT_MONITOR@ attaches directly to quest_vr_audio.monitor.
  enter_vr_audio

  # Ensure daemon is idle before starting, and fail safely back to laptop if start fails
  "$EMERSIA" stop >/dev/null 2>&1 || true
  local start_err
  if ! start_err=$("$EMERSIA" --fps 60 start VR-LEFT VR-CENTER VR-RIGHT 2>&1 >/dev/null); then
    log "emersia start failed ($start_err) — restoring laptop display"
    leave_vr
    return 1
  fi

  # Highlight active monitor + inhibit lid-suspend/idle ONLY while wearing
  start_inhibit
  start_border
  vr_active=1
  log "VR mode active (Left=ws${l1:-?}[4], Center=ws${c1:-?}-${c3:-?}[1-3], Right=ws${r1:-?}[5], audio=$VR_AUDIO_SINK)"
}

leave_vr() {
  local active_ws clients_json
  active_ws=$(focused_canonical_ws)

  # Snapshot regular windows (workspace.id > 0; never touch special workspaces)
  clients_json=$(hyprctl clients -j 2>/dev/null || echo '[]')
  local id_left id_center id_right
  id_left=$(monitor_id_of VR-LEFT || true)
  id_center=$(monitor_id_of VR-CENTER || true)
  id_right=$(monitor_id_of VR-RIGHT || true)

  local w1="" w2="" w3="" w4="" w5=""
  if [[ -n $id_center ]]; then
    while IFS=$'\t' read -r addr wid; do
      [[ -z $addr ]] && continue
      [[ -n ${SAVED_EXTRA_WS[$addr]:-} ]] && continue
      local slot
      slot=$(ws_slot_in_block "$wid")
      case "$slot" in
        1) w1+="$addr " ;;
        2) w2+="$addr " ;;
        3) w3+="$addr " ;;
        *) w1+="$addr " ;;
      esac
    done < <(jq -r --argjson id "$id_center" '.[] | select(.monitor == $id and .workspace.id > 0) | "\(.address)\t\(.workspace.id)"' <<<"$clients_json")
  fi
  if [[ -n $id_left ]]; then
    while IFS= read -r addr; do
      [[ -z $addr ]] && continue
      [[ -n ${SAVED_EXTRA_WS[$addr]:-} ]] && continue
      w4+="$addr "
    done < <(jq -r --argjson id "$id_left" '.[] | select(.monitor == $id and .workspace.id > 0) | .address' <<<"$clients_json")
  fi
  if [[ -n $id_right ]]; then
    while IFS= read -r addr; do
      [[ -z $addr ]] && continue
      [[ -n ${SAVED_EXTRA_WS[$addr]:-} ]] && continue
      w5+="$addr "
    done < <(jq -r --argjson id "$id_right" '.[] | select(.monitor == $id and .workspace.id > 0) | .address' <<<"$clients_json")
  fi

  log "Headset off — folding VR-LEFT/CENTER/RIGHT back to laptop WS 1..5 (focus ws $active_ws)"

  "$EMERSIA" stop >/dev/null 2>&1 || true
  leave_vr_audio
  stop_border
  stop_inhibit

  # Ensure VR-* outputs sit clear of eDP-1 (0x0) before re-enabling the laptop
  # display so Hyprland never sees an overlap between eDP-1 and VR-LEFT.
  sanitize_vr_monitor_positions
  if hyprctl monitors -j 2>/dev/null | jq -e 'any(.[]; (.name | startswith("VR-")) and (.x < 3200))' >/dev/null 2>&1; then
    hyprctl reload >/dev/null 2>&1 || true
    sleep 0.15
  fi

  # Re-enable internal display BEFORE removing VR monitors
  omarchy hyprland monitor internal on >/dev/null 2>&1 || true
  sleep 0.5

  remove_any_vr_monitors
  sleep 0.4

  for addr in $w1; do move_window_to_ws "$addr" "1"; done
  for addr in $w2; do move_window_to_ws "$addr" "2"; done
  for addr in $w3; do move_window_to_ws "$addr" "3"; done
  for addr in $w4; do move_window_to_ws "$addr" "4"; done
  for addr in $w5; do move_window_to_ws "$addr" "5"; done
  for addr in "${!SAVED_EXTRA_WS[@]}"; do
    move_window_to_ws "$addr" "${SAVED_EXTRA_WS[$addr]}"
  done
  SAVED_EXTRA_WS=()

  hyprctl dispatch "hl.dsp.focus({ monitor = \"eDP-1\" })" >/dev/null 2>&1 || true
  hyprctl dispatch "hl.dsp.focus({ workspace = \"$active_ws\" })" >/dev/null 2>&1 || true
  vr_active=0
  log "Laptop mode restored (eDP-1 on, border off, encoder idle)"
}

on_signal() {
  stopping=1
}
trap on_signal INT TERM

# Allow sourcing functions in unit tests without running the daemon loop
if [[ "${OMARCHY_VR_SOURCE_ONLY:-0}" == "1" ]]; then
  return 0 2>/dev/null || exit 0
fi

log "Watching emersia-daemon for Quest 3 on-head presence (4 | 1-2-3 | 5)..."

if (( $(headset_worn) > 0 )); then
  enter_vr || true
elif has_monitor VR-LEFT || has_monitor VR-CENTER || has_monitor VR-RIGHT || has_monitor VR-1 || has_monitor VR-2 || has_monitor VR-3; then
  leave_vr
else
  stop_border
fi

while (( ! stopping )); do
  n=$(headset_worn)
  if (( n > 0 )); then
    zero_ticks=0
    if (( vr_active == 0 )); then
      worn_ticks=$((worn_ticks + 1))
      if (( worn_ticks >= ENTER_CONFIRM_TICKS )); then
        enter_vr || sleep 3
        worn_ticks=0
        stalled_ticks=0
      fi
    elif (( $(stream_is_active) == 0 )); then
      stalled_ticks=$((stalled_ticks + 1))
      if (( stalled_ticks >= 2 )) \
         && has_monitor VR-LEFT && has_monitor VR-CENTER && has_monitor VR-RIGHT; then
        log "Emersia stream dropped while headset worn — restarting VR-LEFT/CENTER/RIGHT"
        "$EMERSIA" --fps 60 start VR-LEFT VR-CENTER VR-RIGHT >/dev/null 2>&1 || true
        stalled_ticks=0
      fi
    else
      stalled_ticks=0
    fi
  else
    worn_ticks=0
    stalled_ticks=0
    if (( vr_active == 1 )); then
      zero_ticks=$((zero_ticks + 1))
      if (( zero_ticks >= DISCONNECT_GRACE_TICKS )); then
        leave_vr
        zero_ticks=0
      fi
    fi
  fi
  sleep 0.5 &
  wait $! 2>/dev/null || true
done

if ((vr_active)) || has_monitor VR-LEFT || has_monitor VR-CENTER || has_monitor VR-RIGHT; then
  leave_vr
else
  stop_border
  stop_inhibit
  "$EMERSIA" stop >/dev/null 2>&1 || true
fi
