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
