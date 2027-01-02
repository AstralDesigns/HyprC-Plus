-- Layer rules
--
-- No `xray` here on purpose: Hyprland 0.57 resolves it per layer surface
-- (IHyprRenderer::shouldUseNewBlurOptimizations), so a rule that sets
-- xray = true forces the precomputed-blur path for its namespace even when the
-- global decoration:blur:xray is off. Layer rules are also applied AFTER
-- hyprviz-state.lua (hyprland.lua loads it last), so the generated
-- namespace = ".*" x-ray rule would lose to a hardcoded one here and the
-- Control Center X-Ray toggle would look dead on the bar/dock/popups. The
-- wildcard rule owns x-ray; these rules keep blur / no_anim / ignore_alpha.
hl.layer_rule({
    name = "layer-rule-1",
    match = {
        namespace = "rofi",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-2",
    match = {
        namespace = "rofi",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-3",
    match = {
        namespace = "hyprcandy-dock",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-4",
    match = {
        namespace = "hyprcandy-dock",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-5",
    match = {
        namespace = "hyprcandy-launcher",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-6",
    match = {
        namespace = "hyprcandy-launcher",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-7",
    match = {
        namespace = "quickshell",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-8",
    match = {
        namespace = "quickshell",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-9",
    match = {
        namespace = "quickshell:overview",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-10",
    match = {
        namespace = "quickshell:overview",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-11",
    match = {
        namespace = "quickshell:weather-popup",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-12",
    match = {
        namespace = "quickshell:weather-popup",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-13",
    match = {
        namespace = "quickshell:sysmon-popup",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-14",
    match = {
        namespace = "quickshell:sysmon-popup",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-15",
    match = {
        namespace = "quickshell:clock-popup",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-16",
    match = {
        namespace = "quickshell:clock-popup",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-17",
    match = {
        namespace = "quickshell:calendar-popup",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-18",
    match = {
        namespace = "quickshell:calendar-popup",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-19",
    match = {
        namespace = "quickshell:systraypopup",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-20",
    match = {
        namespace = "quickshell:systraypopup",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-21",
    match = {
        namespace = "quickshell:desktop",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-22",
    match = {
        namespace = "quickshell:desktop",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-23",
    match = {
        namespace = "quickshell:wallpaper",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-24",
    match = {
        namespace = "quickshell:wallpaper",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-25",
    match = {
        namespace = "quickshell:startmenu",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-26",
    match = {
        namespace = "quickshell:startmenu",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-27",
    match = {
        namespace = "quickshell-controlcenter",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-28",
    match = {
        namespace = "quickshell-controlcenter",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-29",
    match = {
        namespace = "quickshell:notifications:toasts",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-30",
    match = {
        namespace = "quickshell:notifications:toasts",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-31",
    match = {
        namespace = "quickshell:notifications:history",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-32",
    match = {
        namespace = "quickshell:notifications:history",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-33",
    match = {
        namespace = "quickshell:clock-widget",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-34",
    match = {
        namespace = "quickshell:clock-widget",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-35",
    match = {
        namespace = "quickshell:weather-widget",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-36",
    match = {
        namespace = "quickshell:weather-widget",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-37",
    match = {
        namespace = "quickshell:sysmon-widget",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-38",
    match = {
        namespace = "quickshell:sysmon-widget",
    },
    ignore_alpha = 0.01,
})
hl.layer_rule({
    name = "layer-rule-39",
    match = {
        namespace = "hyprcandy-trash-dialog",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-40",
    match = {
        namespace = "hyprcandy-trash-dialog",
    },
    ignore_alpha = 0.01,
})
-- Detached Productivity popup (websearch + workspace), bar/web-shell.qml.
-- Same blur/no-anim/ignore-alpha treatment as hyprcandy-launcher so its
-- frosted card (WebPopup.qml) composites over the desktop like the other
-- shell layers.
hl.layer_rule({
    name = "layer-rule-41",
    match = {
        namespace = "hyprcandy-web",
    },
    blur = true,
    no_anim = true,
})
hl.layer_rule({
    name = "layer-rule-42",
    match = {
        namespace = "hyprcandy-web",
    },
    ignore_alpha = 0.01,
})
