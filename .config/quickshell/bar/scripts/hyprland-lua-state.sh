#!/bin/bash
# HyprCandyPlus Hyprland Lua mutable state helper.
# Stores values in ~/.config/hyprcandy/hyprcandy-bar.conf for Quickshell
# and renders ~/.config/hypr/hyprviz-state.lua for Hyprland 0.55+ Lua configs.

set -euo pipefail

STATE_CONF="${HYPRCANDY_HYPR_STATE_CONF:-$HOME/.config/hyprcandy/hyprcandy-bar.conf}"
LUA_STATE="${HYPRCANDY_HYPR_LUA_STATE:-$HOME/.config/hypr/hyprviz-state.lua}"
LUA_BASE="${HYPRCANDY_HYPR_BASE_LUA:-$HOME/.config/hypr/hyprviz.lua}"
LEGACY_CONF="${HYPRCANDY_HYPR_LEGACY_CONF:-$HOME/.config/hypr/hyprviz.conf}"

mkdir -p "$(dirname "$STATE_CONF")" "$(dirname "$LUA_STATE")"

ensure_section() {
    touch "$STATE_CONF"
    grep -q '^\[hyprland\]' "$STATE_CONF" 2>/dev/null || printf '\n[hyprland]\n' >> "$STATE_CONF"
}

# In-memory mirror of the [hyprland] section. The input registry below has ~54
# keys, so re-grepping the conf per key would fork an awk per rendered line;
# one pass per invocation instead. An empty stored value always means "no
# override" (same rule read_state has always used), so empty keys are not cached.
declare -A _STATE=()
_STATE_LOADED=""

state_load() {
    if [ -n "$_STATE_LOADED" ]; then return 0; fi
    _STATE_LOADED=1
    local line key value
    while IFS= read -r line; do
        case "$line" in *=*) ;; *) continue ;; esac
        key="${line%%=*}"
        value="${line#*=}"
        if [ -n "$value" ]; then _STATE["$key"]="$value"; fi
    done < <(awk '/^\[hyprland\]/{s=1;next} /^\[/{s=0} s' "$STATE_CONF" 2>/dev/null || true)
    return 0
}

state_value() {
    state_load
    printf '%s\n' "${_STATE[$1]:-}"
}

read_state() {
    local key="$1"
    awk -F= -v key="$key" '
        /^\[hyprland\]/{s=1; next}
        /^\[/{s=0}
        s && $1==key {v=substr($0, index($0,"=")+1)}
        END{if (v != "") print v}
    ' "$STATE_CONF" 2>/dev/null || true
}

write_state() {
    local key="$1" value="$2" tmp
    ensure_section
    _STATE_LOADED=""      # drop the mirror so the next read sees the new file
    tmp="$(mktemp)"
    awk -v key="$key" -v val="$value" '
        BEGIN{section=0; done=0}
        /^\[hyprland\]/{section=1; print; next}
        /^\[/{if(section && !done){print key "=" val; done=1}; section=0; print; next}
        section && $0 ~ "^" key "=" {if(!done){print key "=" val; done=1}; next}
        {print}
        END{if(section && !done) print key "=" val}
    ' "$STATE_CONF" > "$tmp"
    mv "$tmp" "$STATE_CONF"
}

num_or_empty() {
    local value="${1:-}"
    [[ "$value" =~ ^-?[0-9]+([.][0-9]+)?$ ]] && printf '%s\n' "$value"
}

clamp_int() {
    local value="$1" min="$2" max="$3" fallback="$4"
    value="$(printf '%s' "$value" | grep -oE '^-?[0-9]+' | head -1 || true)"
    [ -n "$value" ] || value="$fallback"
    [ "$value" -lt "$min" ] 2>/dev/null && value="$min"
    [ "$value" -gt "$max" ] 2>/dev/null && value="$max"
    printf '%s\n' "$value"
}

clamp_float() {
    local value="$1" min="$2" max="$3" fallback="$4"
    value="$(printf '%s' "$value" | grep -oE '^[0-9]+([.][0-9]+)?' | head -1 || true)"
    [ -n "$value" ] || value="$fallback"
    awk -v v="$value" -v min="$min" -v max="$max" 'BEGIN{if(v<min)v=min;if(v>max)v=max;printf "%.2f", v}'
}

legacy_default() {
    local key="$1" value=""
    case "$key" in
        opacity)
            value="$(grep -m1 'active_opacity[[:space:]]*=' "$LEGACY_CONF" 2>/dev/null | grep -oE '[0-9]+([.][0-9]+)?' | head -1 || true)"
            printf '%s\n' "${value:-1.00}" ;;
        blur_size)
            value="$(awk '/blur[[:space:]]*= *\{|blur[[:space:]]*\{/{b=1;next} b&&/}/{b=0} b&&/size[[:space:]]*=/{match($0,/[0-9]+/);print substr($0,RSTART,RLENGTH);exit}' "$LEGACY_CONF" 2>/dev/null || true)"
            printf '%s\n' "${value:-6}" ;;
        blur_passes)
            value="$(awk '/blur[[:space:]]*= *\{|blur[[:space:]]*\{/{b=1;next} b&&/}/{b=0} b&&/passes[[:space:]]*=/{match($0,/[0-9]+/);print substr($0,RSTART,RLENGTH);exit}' "$LEGACY_CONF" 2>/dev/null || true)"
            printf '%s\n' "${value:-2}" ;;
        gaps_in)
            value="$(grep -m1 'gaps_in[[:space:]]*=' "$LEGACY_CONF" 2>/dev/null | grep -oE '[0-9]+' | head -1 || true)"
            printf '%s\n' "${value:-4}" ;;
        gaps_out)
            value="$(grep -m1 'gaps_out[[:space:]]*=' "$LEGACY_CONF" 2>/dev/null | grep -oE '[0-9]+' | head -1 || true)"
            printf '%s\n' "${value:-12}" ;;
        border_size)
            value="$(grep -m1 'border_size[[:space:]]*=' "$LEGACY_CONF" 2>/dev/null | grep -oE '[0-9]+' | head -1 || true)"
            printf '%s\n' "${value:-3}" ;;
        rounding)
            value="$(grep -m1 'rounding[[:space:]]*=' "$LEGACY_CONF" 2>/dev/null | grep -oE '[0-9]+' | head -1 || true)"
            printf '%s\n' "${value:-8}" ;;
        active_border)
            value="$(awk -F= '/col\.active_border[[:space:]]*=/{gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2; exit}' "$LEGACY_CONF" 2>/dev/null || true)"
            printf '%s\n' "${value:-\$inverse_primary}" ;;
        inactive_border)
            value="$(awk -F= '/col\.inactive_border[[:space:]]*=/{gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2; exit}' "$LEGACY_CONF" 2>/dev/null || true)"
            printf '%s\n' "${value:-\$background}" ;;
        xray) echo "false" ;;
        *) echo "" ;;
    esac
}

get_value() {
    local key="$1" value
    value="$(state_value "$key")"
    [ -n "$value" ] || value="$(legacy_default "$key")"
    printf '%s\n' "$value"
}

lua_string() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

color_expr() {
    local value="$1" name
    value="$(printf '%s' "$value" | xargs)"
    if [[ "$value" =~ ^\$[A-Za-z_][A-Za-z0-9_]*$ ]]; then
        name="${value#\$}"
        printf '%s' "$name"
    elif [[ "$value" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
        printf '%s' "$value"
    else
        printf '"%s"' "$(lua_string "$value")"
    fi
}

emit_num_key() {
    local indent="$1" name="$2" value="$3"
    if [ -n "$value" ]; then
        printf '%s%s = %s,\n' "$indent" "$name" "$value"
    fi
    return 0
}

# ── Hyprland input option registry ────────────────────────────────────────────
# Single source of truth for every tunable input option: which [hyprland] conf key
# holds it, which Hyprland option it maps to, how to type the Lua literal, and the
# bounds used to clamp incoming values (also published to the Control Center so its
# sliders cannot offer a range Hyprland would reject).
#
# Row: option-path|type|min|max|default|step
#   option-path  Hyprland option after the "input:" prefix. The conf key is the same
#                string with ':' turned into '_'
#                (touchpad:scroll_factor -> touchpad_scroll_factor), which keeps the
#                pre-existing kb_layout / kb_variant / kb_model / kb_options keys and
#                their stored values working unchanged.
#   type         str | bool | int | float
#   min/max      clamp bounds, empty for str/bool
#   default      documented Hyprland default; only a last-resort fallback for
#                `input-get` when hyprctl is unavailable, never written implicitly
#   step         slider increment hint for the UI (empty = not a slider)
#
# Verified against Hyprland 0.57.2 (`hyprctl -j --batch getoption input:...`) and the
# config-options table on wiki.hypr.land. vec2 options (tablet active_area_*/region_*)
# are deliberately absent: they need two fields per value and the Lua renderer here
# only emits scalars.
# Held as a string instead of a `cat` heredoc so it can be parsed without forking;
# see input_rows_load(). No row contains a single quote, hence the plain quoting.
INPUT_ROWS='kb_layout|str|||us|
kb_variant|str||||
kb_model|str||||
kb_options|str||||
kb_rules|str||||
kb_file|str||||
numlock_by_default|bool|||false|
repeat_rate|int|0|200|25|1
repeat_delay|int|0|2000|600|10
resolve_binds_by_sym|bool|||false|
sensitivity|float|-1|1|0|0.05
accel_profile|str||||
follow_mouse|int|0|3|1|1
follow_mouse_threshold|float|0|500|0|1
follow_mouse_shrink|int|0|300|0|1
mouse_refocus|bool|||true|
float_switch_override_focus|int|0|2|1|1
focus_on_close|int|0|2|0|1
off_window_axis_events|int|0|3|1|1
swallow_focus_click|bool|||false|
special_fallthrough|bool|||false|
left_handed|bool|||false|
force_no_accel|bool|||false|
natural_scroll|bool|||false|
scroll_factor|float|0|100|1|0.1
scroll_button|int|0|300|0|1
scroll_button_lock|bool|||false|
scroll_method|str||||
scroll_points|str||||
rotation|int|0|359|0|1
emulate_discrete_scroll|int|0|2|1|1
touchpad:natural_scroll|bool|||false|
touchpad:scroll_factor|float|0|100|1|0.1
touchpad:tap_to_click|bool|||true|
touchpad:tap_and_drag|bool|||true|
touchpad:drag_lock|int|0|2|0|1
touchpad:drag_3fg|int|0|2|0|1
touchpad:tap_button_map|str|||lrm|
touchpad:clickfinger_behavior|bool|||false|
touchpad:middle_button_emulation|bool|||false|
touchpad:flip_x|bool|||false|
touchpad:flip_y|bool|||false|
touchpad:disable_while_typing|bool|||true|
touchdevice:enabled|bool|||true|
touchdevice:output|str|||auto|
touchdevice:transform|int|0|6|0|1
virtualkeyboard:release_pressed_on_close|bool|||false|
virtualkeyboard:share_states|int|0|2|2|1
tablet:enabled|bool|||true|
tablet:output|str||||
tablet:transform|int|0|6|0|1
tablet:left_handed|bool|||false|
tablet:relative_input|bool|||false|
tablet:absolute_region_position|bool|||false|
'

input_registry() { printf '%s\n' "$INPUT_ROWS"; }

# The registry is parsed into parallel arrays once per invocation. Walking it with
# `read` plus a command substitution per key measured ~1.1s for a single render, and
# every slider drag runs `set` -> write_state -> render_lua, so the hot path is kept
# fork-free: direct array reads, bash-only escaping and normalising.
declare -a IN_PATH=() IN_TYPE=() IN_MIN=() IN_MAX=() IN_DEF=() IN_STEP=()
IN_COUNT=0

input_rows_load() {
    if [ "$IN_COUNT" -gt 0 ]; then return 0; fi
    local path type min max def step
    while IFS='|' read -r path type min max def step; do
        if [ -z "$path" ]; then continue; fi
        case "$path" in \#*) continue ;; esac
        IN_PATH+=("$path"); IN_TYPE+=("$type"); IN_MIN+=("$min")
        IN_MAX+=("$max"); IN_DEF+=("$def"); IN_STEP+=("$step")
        IN_COUNT=$((IN_COUNT + 1))
    done <<< "$INPUT_ROWS"
    return 0
}

# hyprctl answers 1.000000 / -0.500000; the config should read 1 / -0.5. Result in
# $TRIMMED (out-parameter, again to avoid a subshell per key).
float_trim() {
    TRIMMED="$1"
    case "$TRIMMED" in *.*) ;; *) return 0 ;; esac
    while [[ "$TRIMMED" == *.* && "$TRIMMED" == *0 ]]; do TRIMMED="${TRIMMED%0}"; done
    TRIMMED="${TRIMMED%.}"
    if [ -z "$TRIMMED" ] || [ "$TRIMMED" = "-" ]; then TRIMMED="0"; fi
    return 0
}

# Signed-safe numeric clamp. clamp_float() above strips the leading '-', which
# would snap every negative input:sensitivity to its default, and clamp_int() is
# int-only; this one handles both types and both signs and falls back to the
# registry default for anything that is not a number at all.
num_clamp() {
    awk -v v="${1:-}" -v min="${2:-}" -v max="${3:-}" -v fb="${4:-0}" -v mode="${5:-int}" '
        BEGIN {
            if (v !~ /^-?[0-9]+([.][0-9]+)?$/) { v = fb }
            if (min != "" && v + 0 < min + 0) { v = min }
            if (max != "" && v + 0 > max + 0) { v = max }
            if (mode == "float") { printf "%g", v } else { printf "%d", v }
        }'
}

# Registry type -> Lua literal, returned in $INPUT_LIT so the render loop stays
# fork-free. A non-zero status means "not a valid literal for this type" and the
# caller skips the key: hyprviz-state.lua is loaded on every reload, so one
# malformed line would cost the whole config. Values are already inside their
# registry bounds (set clamped them through input_clamp); this only checks shape.
input_lua_literal() {
    local type="$1" value="$2"
    INPUT_LIT=""
    case "$type" in
        str)
            value="${value//\\/\\\\}"
            value="${value//\"/\\\"}"
            INPUT_LIT="\"$value\"" ;;
        bool)
            case "$value" in true|1|on|yes|y|t) INPUT_LIT='true' ;; *) INPUT_LIT='false' ;; esac ;;
        int)
            if [[ "$value" =~ ^-?[0-9]+$ ]]; then
                INPUT_LIT="$value"
            else
                return 1
            fi ;;
        float)
            if [[ "$value" =~ ^-?[0-9]+([.][0-9]+)?$ ]]; then
                float_trim "$value"
                INPUT_LIT="$TRIMMED"
            else
                return 1
            fi ;;
        *)
            return 1 ;;
    esac
    return 0
}

# Normalise a stored value to the kind of literal the registry expects for its key,
# for `set KEY VALUE`. Unknown keys return 1 so the caller's legacy handling stays
# in charge of them.
input_clamp() {
    local key="$1" value="$2" i path type
    input_rows_load
    for (( i = 0; i < IN_COUNT; i++ )); do
        path="${IN_PATH[i]}"
        if [ "$key" != "${path//:/_}" ]; then continue; fi
        type="${IN_TYPE[i]}"
        case "$type" in
            str) printf '%s\n' "$value" ;;
            bool) num_clamp_bool "$value" ;;
            int) num_clamp "$value" "${IN_MIN[i]}" "${IN_MAX[i]}" "${IN_DEF[i]}" int ;;
            float) num_clamp "$value" "${IN_MIN[i]}" "${IN_MAX[i]}" "${IN_DEF[i]}" float ;;
            *) return 1 ;;
        esac
        return 0
    done
    return 1
}

num_clamp_bool() {
    case "${1:-}" in
        true|1|on|yes|y|t) printf 'true\n' ;;
        *) printf 'false\n' ;;
    esac
}

# Remove every registered input key from the conf and re-render. One awk pass (not a
# write_state per key) so the Control Center's "reset" stays instant.
input_clear_all() {
    input_rows_load
    ensure_section
    local keys="" i tmp
    for (( i = 0; i < IN_COUNT; i++ )); do
        keys+="${IN_PATH[i]//:/_}"$'\n'
    done
    tmp="$(mktemp)"
    awk -v keys="$keys" '
        BEGIN { n = split(keys, a, "\n"); for (i = 1; i <= n; i++) if (a[i] != "") drop[a[i]] = 1 }
        /^\[hyprland\]/ { s = 1; print; next }
        /^\[/           { s = 0; print; next }
        s {
            eq = index($0, "=")
            if (eq > 0 && substr($0, 1, eq - 1) in drop) next
            print; next
        }
        { print }
    ' "$STATE_CONF" > "$tmp"
    mv "$tmp" "$STATE_CONF"
    _STATE_LOADED=""
    render_lua
    return 0
}

# Accept either spelling of an input key (touchpad:natural_scroll or the conf's
# touchpad_natural_scroll) and always return the conf form, so a caller cannot
# accidentally persist a colon key that render_input_block would never look up.
# Keys outside the registry (opacity, blur_size, …) pass through untouched.
input_key_of() {
    local k="$1" u i
    u="${k//:/_}"
    input_rows_load
    for (( i = 0; i < IN_COUNT; i++ )); do
        if [ "${IN_PATH[i]//:/_}" = "$u" ]; then printf '%s\n' "$u"; return 0; fi
    done
    printf '%s\n' "$k"
    return 0
}

# Batch write for `set-all k=v ...`: clamps like `set`, renders once at the end.
# An empty value clears the override (argv cannot carry a null `set` argument).
# Called with a real argv list from Quickshell, so no shell quoting is involved.
input_set_all() {
    local kv key value _c
    for kv in "$@"; do
        key="${kv%%=*}"
        value="${kv#*=}"
        if [ -z "$key" ] || [ "$key" = "$kv" ]; then continue; fi
        key="$(input_key_of "$key")"
        if [ -n "$value" ]; then
            if _c="$(input_clamp "$key" "$value")"; then value="$_c"; fi
        fi
        write_state "$key" "$value"
    done
    render_lua
    return 0
}

# Emit `input = { ... }` from every override present in the state conf. Keys whose
# stored value is empty are skipped, which preserves the long-standing kb_* rule
# that "unset" means "let hyprviz.lua decide" rather than "force the factory
# default". Nested blocks (touchpad, touchdevice, virtualkeyboard, tablet) are
# emitted in the order they first appear in the registry.
render_input_block() {
    input_rows_load
    state_load
    local i path type key value name leaf lit top=""
    local -a sub_order=()
    local -A sub_body=()

    for (( i = 0; i < IN_COUNT; i++ )); do
        path="${IN_PATH[i]}"
        key="${path//:/_}"
        value="${_STATE[$key]:-}"
        if [ -z "$value" ]; then continue; fi
        if ! input_lua_literal "${IN_TYPE[i]}" "$value"; then continue; fi
        lit="$INPUT_LIT"

        if [[ "$path" == *:* ]]; then
            name="${path%%:*}"
            leaf="${path#*:}"
            if [ -z "${sub_body[$name]+set}" ]; then
                sub_order+=("$name")
                sub_body["$name"]=""
            fi
            sub_body["$name"]+="            $leaf = $lit,"
            sub_body["$name"]+=$'\n'
        else
            top+="        $path = $lit,"
            top+=$'\n'
        fi
    done

    if [ -z "$top" ] && [ "${#sub_order[@]}" -eq 0 ]; then
        return 0
    fi

    printf '%s\n' '    input = {'
    if [ -n "$top" ]; then printf '%s' "$top"; fi
    for name in "${sub_order[@]}"; do
        printf '        %s = {\n' "$name"
        printf '%s' "${sub_body[$name]}"
        printf '%s\n' '        },'
    done
    printf '%s\n' '    },'
    return 0
}

# "key<TAB>value<TAB>type<TAB>min<TAB>max<TAB>step" for every registered option, in
# registry order. The Control Center's Input tab seeds itself with one call to this
# instead of reading the conf (which knows nothing about what hyprviz.lua sets).
# Value precedence: stored override -> live hyprctl -> registry default, so the tab
# is right even in the window between a write and the reload that applies it.
input_get_all() {
    input_rows_load
    state_load
    local i path type min max def step key value name opt kind line
    local -A live=()
    # Patterns kept in variables: quoting them inside [[ ]] would make bash treat
    # them as literal strings rather than EREs.
    local re_opt='"option":[[:space:]]*"input:([^"]*)"'
    local re_str='"str":[[:space:]]*"([^"]*)"'
    local re_num='"(int|float|bool)":[[:space:]]*([^,}[:space:]]+)'

    local reqs=""
    for (( i = 0; i < IN_COUNT; i++ )); do
        if [ -n "$reqs" ]; then reqs+=";"; fi
        reqs+="getoption input:${IN_PATH[i]}"
    done

    # One batched request: 54 individual hyprctl calls measured at ~2s, this is ~40ms.
    # str is matched first and up to its closing quote so a comma inside a value
    # (kb_options "ctrl:swapcaps,altwin:swap_alt_win") is not truncated.
    while IFS= read -r line; do
        if [ -z "$line" ]; then continue; fi
        if [[ "$line" =~ $re_opt ]]; then
            opt="${BASH_REMATCH[1]}"
        else
            continue
        fi
        if [[ "$line" =~ $re_str ]]; then
            kind="str"
            value="${BASH_REMATCH[1]}"
        elif [[ "$line" =~ $re_num ]]; then
            kind="${BASH_REMATCH[1]}"
            value="${BASH_REMATCH[2]}"
        else
            continue
        fi
        # Hyprland reports an unset string as [[EMPTY]] and touchdevice:output's
        # auto-detection as [[Auto]]; both mean "no explicit value" here.
        case "$value" in \[\[*\]\]) value="" ;; esac
        if [ "$kind" = "float" ]; then
            float_trim "$value"
            value="$TRIMMED"
        fi
        live["$opt"]="$value"
    done < <(hyprctl -j --batch "$reqs" 2>/dev/null || true)

    for (( i = 0; i < IN_COUNT; i++ )); do
        path="${IN_PATH[i]}"
        type="${IN_TYPE[i]}"
        min="${IN_MIN[i]}"; max="${IN_MAX[i]}"; def="${IN_DEF[i]}"; step="${IN_STEP[i]}"
        key="${path//:/_}"
        value="${_STATE[$key]:-}"
        if [ -z "$value" ] && [ -n "${live[$path]+set}" ]; then
            value="${live[$path]}"
        fi
        if [ -z "$value" ] && [ -n "$def" ] && [ "$type" != "str" ]; then
            value="$def"
        fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$key" "$value" "$type" "$min" "$max" "$step"
    done
    return 0
}

render_plugin_block() {
    # hc-hyprbars (the window title-bar plugin shipped in bar/hc-hyprbars) draws a
    # bar on every window, and the desktop's rule is that the bar matches the
    # window border. The Control Center's Desktop-tab border pickers only write
    # active_border / inactive_border, so the bar colours are derived from those
    # same expressions here rather than being a second setting to keep in sync --
    # emitted as variable names, which also means a theme change moves the
    # border, the bar and the buttons together on the next reload.
    # Nothing is emitted when the state holds no border override, leaving
    # hyprviz.lua's own bar defaults (the same variables, un-overridden) in charge.
    #
    # Two spellings matter here and neither is cosmetic:
    #   * the table key is hc_hyprbars, not ["hc-hyprbars"]: Hyprland stores every
    #     config name with ':' and '-' rewritten to '.' and '_' and then looks
    #     hl.config's paths up verbatim, so a hyphenated key never matches.
    #   * the block is guarded by the Lua namespace existing. The plugin is loaded
    #     at hyprland.start, so the first parse of a fresh session has no
    #     plugin:hc_hyprbars:* keys at all and an unguarded write would be
    #     reported as an unknown config key on every single boot.
    local active="$1" inactive="$2"
    if [ -z "$active" ] && [ -z "$inactive" ]; then return 0; fi
    printf '%s\n' ''
    printf '%s\n' '-- Bar colours track the window border; see bar/hc-hyprbars in hyprviz.lua.'
    printf '%s\n' 'if hl.plugin and hl.plugin.hc_hyprbars then'
    printf '%s\n' '    hl.config({'
    printf '%s\n' '        plugin = {'
    printf '%s\n' '            hc_hyprbars = {'
    if [ -n "$active" ]; then
        printf '                bar_color = %s,\n' "$(color_expr "$active")"
    fi
    if [ -n "$inactive" ]; then
        printf '                bar_color_inactive = %s,\n' "$(color_expr "$inactive")"
    fi
    printf '%s\n' '            },'
    printf '%s\n' '        },'
    printf '%s\n' '    })'
    printf '%s\n' 'end'
    return 0
}

render_lua() {
    local opacity blur_size blur_passes gaps_in gaps_out border_size rounding active_border inactive_border xray
    opacity="$(state_value opacity)"
    blur_size="$(state_value blur_size)"
    blur_passes="$(state_value blur_passes)"
    gaps_in="$(state_value gaps_in)"
    gaps_out="$(state_value gaps_out)"
    border_size="$(state_value border_size)"
    rounding="$(state_value rounding)"
    active_border="$(state_value active_border)"
    inactive_border="$(state_value inactive_border)"
    xray="$(state_value xray)"

    {
        printf '%s\n' '-- HyprCandyPlus mutable Hyprland Lua state.'
        printf '%s\n' '-- Generated by Quickshell Control Center and helper scripts; edit sliders instead of this file.'
        printf '%s\n\n' '-- Loaded after hyprviz.lua, so keys below override migrated defaults.'
        # Bridge for window-rules.lua. A Lua window rule has exactly one border key
        # (`border_color`), and Hyprland assigns it to *both* the active and the inactive
        # border colour, so the scratchpad can only follow one picker; it follows the active
        # one. Written as a plain global because this file is loaded before window-rules.lua
        # (see .config/hypr/hyprland.lua) and that rule reads it as `hc_scratchpad_border`.
        if [ -n "$active_border" ]; then
            printf 'hc_scratchpad_border = %s\n\n' "$(color_expr "$active_border")"
        fi
        printf '%s\n' 'hl.config({'
        printf '%s\n' '    general = {'
        emit_num_key '        ' gaps_in "$gaps_in"
        emit_num_key '        ' gaps_out "$gaps_out"
        emit_num_key '        ' border_size "$border_size"
        if [ -n "$active_border" ] || [ -n "$inactive_border" ]; then
            printf '%s\n' '        col = {'
            [ -n "$active_border" ] && printf '            active_border = %s,\n' "$(color_expr "$active_border")"
            [ -n "$inactive_border" ] && printf '            inactive_border = %s,\n' "$(color_expr "$inactive_border")"
            printf '%s\n' '        },'
        fi
        printf '%s\n' '    },'
        printf '%s\n' '    decoration = {'
        emit_num_key '        ' rounding "$rounding"
        if [ -n "$opacity" ]; then
            printf '        active_opacity = %s,\n' "$opacity"
            printf '        inactive_opacity = %s,\n' "$opacity"
        fi
        printf '%s\n' '        blur = {'
        emit_num_key '            ' size "$blur_size"
        emit_num_key '            ' passes "$blur_passes"
        if [ -n "$xray" ]; then
            printf '            xray = %s,\n' "$xray"
        fi
        printf '%s\n' '        },'
        printf '%s\n' '    },'
        render_input_block
        printf '%s\n' '})'
        render_plugin_block "$active_border" "$inactive_border"
        printf '%s\n' ''
        printf '%s\n' 'hl.layer_rule({'
        # Named so a reload reuses this rule object instead of appending a fresh
        # unnamed one to the engine on every pass (unnamed rules are never
        # deduplicated by Hyprland). It is deliberately the last x-ray rule:
        # layer-rules.lua sets no xray anymore, because Hyprland ORs a layer rule's
        # xray with decoration:blur:xray, so a hardcoded `xray = true` there kept
        # the bar/dock/popups x-rayed after the Control Center toggle turned it off.
        printf '%s\n' '    name = "hyprcandy-xray-state",'
        printf '%s\n' '    match = {'
        printf '%s\n' '        namespace = ".*",'
        printf '%s\n' '    },'
        if [ -n "$xray" ]; then
            printf '    xray = %s,\n' "$xray"
        fi
        printf '%s\n' '})'
        printf '%s\n' ''
        printf '%s\n' 'return true'
    } > "$LUA_STATE"
}

set_key() {
    local key="$1" value="$2"
    write_state "$key" "$value"
    render_lua
}

adjust_key() {
    local key="$1" delta="$2" min="$3" max="$4" fallback="$5" mode="${6:-int}" current next
    current="$(get_value "$key")"
    [ -n "$current" ] || current="$fallback"
    if [ "$mode" = "float" ]; then
        next="$(awk -v v="$current" -v d="$delta" -v min="$min" -v max="$max" 'BEGIN{r=v+d;if(r<min)r=min;if(r>max)r=max;printf "%.2f", r}')"
    else
        next=$(( ${current%.*} + delta ))
        [ "$next" -lt "$min" ] && next="$min"
        [ "$next" -gt "$max" ] && next="$max"
    fi
    set_key "$key" "$next"
    printf '%s\n' "$next"
}

case "${1:-}" in
    render) render_lua ;;
    get) get_value "${2:?missing key}" ;;
    input-get) input_get_all ;;
    input-keys) input_registry | awk -F'|' '$1 !~ /^#/ && $1 != "" {gsub(/:/, "_", $1); print $1}' ;;
    set)
        key="${2:?missing key}"; value="${3:?missing value}"
        key="$(input_key_of "$key")"
        case "$key" in
            opacity) value="$(clamp_float "$value" 0 1 1)" ;;
            blur_size) value="$(clamp_int "$value" 0 50 6)" ;;
            blur_passes) value="$(clamp_int "$value" 0 10 2)" ;;
            gaps_in|gaps_out) value="$(clamp_int "$value" 0 100 0)" ;;
            border_size) value="$(clamp_int "$value" 0 20 3)" ;;
            rounding) value="$(clamp_int "$value" 0 50 8)" ;;
            xray) [[ "$value" == "true" || "$value" == "1" || "$value" == "on" ]] && value="true" || value="false" ;;
            *) if _clamped="$(input_clamp "$key" "$value")"; then value="$_clamped"; fi ;;
        esac
        set_key "$key" "$value"
        printf '%s\n' "$value"
        ;;
    clear)
        # Drop an override so the key falls back to hyprviz.lua / Hyprland again.
        # `set KEY ""` cannot express this: it rejects a null argument.
        key="${2:?missing key}"
        write_state "$(input_key_of "$key")" ""
        render_lua
        printf '%s\n' ""
        ;;
    set-all)
        shift
        input_set_all "$@"
        ;;
    input-clear) input_clear_all ;;
    adjust)
        key="${2:?missing key}"; delta="${3:?missing delta}"
        case "$key" in
            opacity) adjust_key opacity "$delta" 0 1 1 float ;;
            blur_size) adjust_key blur_size "$delta" 0 50 6 int ;;
            blur_passes) adjust_key blur_passes "$delta" 0 10 2 int ;;
            gaps_in) adjust_key gaps_in "$delta" 0 100 4 int ;;
            gaps_out) adjust_key gaps_out "$delta" 0 100 12 int ;;
            border_size) adjust_key border_size "$delta" 0 20 3 int ;;
            rounding) adjust_key rounding "$delta" 0 50 8 int ;;
            *) echo "Unknown adjustable key: $key" >&2; exit 2 ;;
        esac
        ;;
    *)
        echo "Usage: $0 render|get KEY|set KEY VALUE|set-all K=V ...|clear KEY|input-get|input-keys|input-clear|adjust KEY DELTA" >&2
        exit 2
        ;;
esac
