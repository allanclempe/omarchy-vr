-- Virtual monitors for Quest VR (Left=WS4, Center=WS1-3, Right=WS5; 1440p matches Emersia's dynamic OpenXR swapchains 1:1).
-- Keep VR-LEFT at x=4000 so it never overlaps eDP-1 (0x0, <=3024px wide) while toggling the laptop panel,
-- and let VR-CENTER/VR-RIGHT pack flush to its right regardless of scale.
hl.monitor({ output = "VR-LEFT", mode = "2560x1440@60", position = "4000x0", scale = 1.25 })
hl.monitor({ output = "VR-CENTER", mode = "2560x1440@60", position = "auto-right", scale = 1.25 })
hl.monitor({ output = "VR-RIGHT", mode = "2560x1440@60", position = "auto-right", scale = 1.25 })
