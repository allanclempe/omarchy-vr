-- VR-aware SUPER+1..5:
--   When Quest VR monitors are active:
--     SUPER+1/2/3 -> Center screen (VR-CENTER) workspaces 1, 2, 3
--     SUPER+4     -> Left screen   (VR-LEFT)
--     SUPER+5     -> Right screen  (VR-RIGHT)
--   When VR monitors aren't active, falls back to standard Omarchy workspaces.
local function vr_move_window(mon_name, slot, follow)
  local win = hl.get_active_window()
  local mon = hl.get_monitor(mon_name)
  if not win or not mon then
    return false
  end
  local prev_mon = hl.get_active_monitor()
  local id = o.workspaces.workspace_id(mon, slot)
  local ws = hl.get_workspace(id)
  if ws and ws.monitor and ws.monitor.name ~= mon.name then
    hl.dispatch(hl.dsp.workspace.move({ workspace = tostring(id), monitor = mon.name }))
  end
  hl.dispatch(hl.dsp.window.move({
    workspace = tostring(id),
    follow = false,
    window = "address:" .. win.address,
  }))
  -- Ensure newly created target workspace lives on the target VR monitor.
  hl.dispatch(hl.dsp.workspace.move({ workspace = tostring(id), monitor = mon.name }))
  if follow ~= false then
    hl.dispatch(hl.dsp.focus({ monitor = mon.name }))
    hl.dispatch(hl.dsp.focus({ workspace = tostring(id) }))
  elseif prev_mon and prev_mon.name ~= mon.name then
    hl.dispatch(hl.dsp.focus({ monitor = prev_mon.name }))
  end
  return true
end

local vr_targets = {
  { mon = "VR-CENTER", slot = 1, label = "VR Center (1)" },
  { mon = "VR-CENTER", slot = 2, label = "VR Center (2)" },
  { mon = "VR-CENTER", slot = 3, label = "VR Center (3)" },
  { mon = "VR-LEFT",   slot = 1, label = "VR Left (4)" },
  { mon = "VR-RIGHT",  slot = 1, label = "VR Right (5)" },
}

for ws, cfg in ipairs(vr_targets) do
  local key = "code:" .. tostring(ws + 9)
  local fallback_focus = o.workspaces.focus(ws)
  local fallback_move = o.workspaces.move_window(ws)
  local fallback_move_silent = o.workspaces.move_window(ws, false)
  local vr_focus = o.workspaces.focus(cfg.slot, cfg.mon)

  o.rebind("SUPER + " .. key, "Switch to " .. cfg.label .. " / workspace " .. ws, function()
    if hl.get_monitor(cfg.mon) then
      vr_focus()
    else
      fallback_focus()
    end
  end)

  o.rebind("SUPER + SHIFT + " .. key, "Move window to " .. cfg.label .. " / workspace " .. ws, function()
    if hl.get_monitor(cfg.mon) then
      vr_move_window(cfg.mon, cfg.slot, true)
    else
      fallback_move()
    end
  end)

  o.rebind("SUPER + SHIFT + ALT + " .. key, "Move window silently to " .. cfg.label .. " / workspace " .. ws, function()
    if hl.get_monitor(cfg.mon) then
      vr_move_window(cfg.mon, cfg.slot, false)
    else
      fallback_move_silent()
    end
  end)
end

-- Double-tap SUPER + SHIFT + arrows (within 350 ms) to move the active window
-- to the adjacent monitor — even when that monitor is empty or holds only
-- floating windows. Single tap keeps normal in-monitor swap with zero delay
-- and stops at the monitor edge instead of pulling a window from the neighbor.
local DOUBLE_TAP_MS = 350
local pending_dir = nil
local pending_addr = nil
local pending_gen = 0

local function has_same_workspace_neighbor(win, dir)
  if win.floating or (win.fullscreen or 0) ~= 0 or not win.workspace then
    return false
  end
  local cx = win.at.x + win.size.x / 2
  local cy = win.at.y + win.size.y / 2
  local w_left, w_right = win.at.x, win.at.x + win.size.x
  local w_top, w_bottom = win.at.y, win.at.y + win.size.y
  for _, other in ipairs(hl.get_workspace_windows(tostring(win.workspace.id))) do
    if other.address ~= win.address and not other.floating then
      local ox = other.at.x + other.size.x / 2
      local oy = other.at.y + other.size.y / 2
      local o_left, o_right = other.at.x, other.at.x + other.size.x
      local o_top, o_bottom = other.at.y, other.at.y + other.size.y
      local y_overlap = o_top < w_bottom and o_bottom > w_top
      local x_overlap = o_left < w_right and o_right > w_left
      if dir == "l" and y_overlap and ox < cx - 1 then
        return true
      elseif dir == "r" and y_overlap and ox > cx + 1 then
        return true
      elseif dir == "u" and x_overlap and oy < cy - 1 then
        return true
      elseif dir == "d" and x_overlap and oy > cy + 1 then
        return true
      end
    end
  end
  return false
end

local arrow_dirs = {
  { key = "LEFT",  dir = "l", label = "Swap left (2x: move to left monitor)" },
  { key = "RIGHT", dir = "r", label = "Swap right (2x: move to right monitor)" },
  { key = "UP",    dir = "u", label = "Swap up (2x: move to up monitor)" },
  { key = "DOWN",  dir = "d", label = "Swap down (2x: move to down monitor)" },
}

for _, cfg in ipairs(arrow_dirs) do
  local swap_fallback = hl.dsp.window.swap({ direction = cfg.dir })
  local move_monitor = o.workspaces.move_window_to_monitor(cfg.dir)

  o.rebind("SUPER + SHIFT + " .. cfg.key, cfg.label, function()
    local win = hl.get_active_window()
    if not win then
      return
    end
    -- No monitor in this direction (e.g. single-screen laptop, outer VR edge):
    -- behave identically to stock Omarchy swap.
    if not hl.get_monitor(cfg.dir) then
      pending_dir = nil
      pending_addr = nil
      hl.dispatch(swap_fallback)
      return
    end

    if pending_dir == cfg.dir and pending_addr == win.address then
      pending_dir = nil
      pending_addr = nil
      pending_gen = pending_gen + 1
      move_monitor()
      return
    end

    pending_gen = pending_gen + 1
    local my_gen = pending_gen
    pending_dir = cfg.dir
    pending_addr = win.address
    hl.timer(function()
      if pending_gen == my_gen then
        pending_dir = nil
        pending_addr = nil
      end
    end, { timeout = DOUBLE_TAP_MS, type = "oneshot" })

    if has_same_workspace_neighbor(win, cfg.dir) then
      hl.dispatch(swap_fallback)
    end
  end)
end
