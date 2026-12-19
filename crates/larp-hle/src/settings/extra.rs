//! The new look's rows for what the layer reads at its start from
//! elsewhere than the settings file: the start options kept in the menu's
//! own file (read by `larp run` before the title starts, the environment
//! and the command line going first), the mouse and camera lines of
//! `controls.ini` (read by `crate::modules::gameinput`), and NVIDIA's
//! shader heap (read at the start, set by `larp nv-profile` as
//! Administrator).

use crate::modules::gameinput::mouse;
use std::sync::Mutex;

use super::State;
use super::menu;

/// Where a start option is kept.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(super) enum Store {
    /// The menu's own file, by its key.
    Menu,
    /// `controls.ini`, by its key.
    Controls,
}

/// A row the layer takes at its next start.
pub(super) struct Start {
    pub(super) key: &'static str,
    pub(super) store: Store,
    /// Its values as kept and the message key of each one's name (or the
    /// name itself when it has no key); the first is the default.
    pub(super) values: &'static [(&'static str, &'static str)],
    /// The variable or option of the command line that goes first.
    pub(super) first: Option<&'static str>,
}

const OFF_ON: &[(&str, &str)] = &[("0", "menu.choice.off"), ("1", "menu.choice.on")];
const ON_OFF: &[(&str, &str)] = &[("1", "menu.choice.on"), ("0", "menu.choice.off")];

/// Every start option, by its key in `LAYOUT` (`+key`).
pub(super) const STARTS: &[Start] = &[
    Start {
        key: "vehicle_auto_center",
        store: Store::Controls,
        values: &[("1", "menu.choice.on"), ("auto", "menu.choice.auto"), ("0", "menu.choice.off")],
        first: Some("LARP_VEHICLE_AUTO_CENTER"),
    },
    Start {
        key: "sensitivity",
        store: Store::Controls,
        values: &[("1", "1"), ("0.25", "0.25"), ("0.5", "0.5"), ("0.75", "0.75"), ("1.25", "1.25"), ("1.5", "1.5"), ("2", "2"), ("3", "3")],
        first: Some("LARP_MOUSE_SENS"),
    },
    Start { key: "invert_y", store: Store::Controls, values: OFF_ON, first: Some("LARP_MOUSE_INVERT_Y") },
    Start { key: "wheel_invert", store: Store::Controls, values: OFF_ON, first: Some("LARP_WHEEL_SCROLL_INVERT") },
    Start {
        key: "controls",
        store: Store::Menu,
        values: &[("auto", "menu.choice.auto"), ("mnk", "look.controls.mnk"), ("pad", "look.controls.pad")],
        first: Some("LARP_CONTROLS"),
    },
    Start {
        key: "prompts",
        store: Store::Menu,
        values: &[("auto", "menu.choice.auto"), ("xbox", "Xbox"), ("playstation", "PlayStation"), ("keys", "look.prompts.keys")],
        first: Some("LARP_PROMPTS"),
    },
    Start {
        key: "ds_triggers",
        store: Store::Menu,
        values: &[("auto", "menu.choice.auto"), ("1", "menu.choice.on"), ("0", "menu.choice.off")],
        first: Some("LARP_DS_TRIGGERS"),
    },
    Start {
        key: "ds_trigger_strength",
        store: Store::Menu,
        values: &[
            ("strong", "look.intensity.strong"),
            ("medium", "look.intensity.medium"),
            ("weak", "look.intensity.weak"),
            ("off", "menu.choice.off"),
        ],
        first: Some("LARP_DS_TRIGGER_STRENGTH"),
    },
    Start {
        key: "ds_lightbar",
        store: Store::Menu,
        values: &[
            ("dynamic", "look.lightbar.dynamic"),
            ("off", "menu.choice.off"),
            ("blue", "look.lightbar.blue"),
            ("red", "look.lightbar.red"),
            ("amber", "look.lightbar.amber"),
            ("magenta", "look.lightbar.magenta"),
            ("white", "look.lightbar.white"),
        ],
        first: Some("LARP_DS_LIGHTBAR"),
    },
    Start {
        key: "ds_haptics",
        store: Store::Menu,
        values: &[("auto", "menu.choice.auto"), ("1", "menu.choice.on"), ("0", "menu.choice.off")],
        first: Some("LARP_DS_HAPTICS"),
    },
    Start {
        key: "haptics_gain",
        store: Store::Menu,
        values: &[
            ("8", "+8 dB"),
            ("0", "0 dB"),
            ("4", "+4 dB"),
            ("6", "+6 dB"),
            ("10", "+10 dB"),
            ("12", "+12 dB"),
            ("14", "+14 dB"),
        ],
        first: Some("LARP_HAPTICS_GAIN_DB"),
    },
    Start { key: "mfg_unlocker", store: Store::Menu, values: OFF_ON, first: Some("LARP_MFG_UNLOCKER") },
    Start {
        key: "fg_backend",
        store: Store::Menu,
        values: &[("ngx", "look.fg_backend.larp"), ("streamline", "Streamline")],
        first: Some("LARP_FG_BACKEND"),
    },
    Start {
        key: "perf_overlay",
        store: Store::Menu,
        values: &[("0", "menu.choice.off"), ("mini", "look.perf.small"), ("1", "look.perf.medium")],
        first: Some("LARP_PERF_OVERLAY"),
    },
    Start { key: "sdr_stripes", store: Store::Menu, values: OFF_ON, first: None },
    Start {
        key: "samogon_stability",
        store: Store::Menu,
        values: &[("off", "menu.choice.off"), ("gentle", "look.samogon.gentle"), ("steady", "look.samogon.steady"), ("clean", "look.samogon.clean")],
        first: None,
    },
    Start {
        key: "samogon_frame_floor",
        store: Store::Menu,
        values: &[
            ("0", "menu.choice.off"), ("30", "30 FPS"), ("40", "40 FPS"), ("48", "48 FPS"), ("60", "60 FPS"),
        ],
        first: None,
    },
    Start {
        key: "samogon_pacing",
        store: Store::Menu,
        values: &[
            ("off", "menu.choice.off"), ("15", "15 FPS"), ("18", "18 FPS"), ("20", "20 FPS"),
            ("24", "24 FPS"), ("25", "25 FPS"), ("desktop", "look.samogon.reserve"),
        ],
        first: None,
    },
    Start {
        key: "samogon_vrs",
        store: Store::Menu,
        values: &[("off", "menu.choice.off"), ("2x1", "2×1"), ("2x2", "2×2"), ("wide", "look.samogon.wide")],
        first: None,
    },
    Start { key: "advisor", store: Store::Menu, values: ON_OFF, first: Some("LARP_NO_ADVISOR") },
    Start {
        key: "panel_shown",
        store: Store::Menu,
        values: &[("0", "menu.choice.off"), ("mini", "look.perf.small"), ("1", "look.perf.medium")],
        first: None,
    },
    Start {
        key: "panel_scale",
        store: Store::Menu,
        values: &[("50", "50%"), ("60", "60%"), ("70", "70%"), ("80", "80%"), ("90", "90%"), ("100", "100%"), ("110", "110%"), ("120", "120%"), ("130", "130%"), ("140", "140%"), ("150", "150%")],
        first: Some("LARP_PANEL_SCALE"),
    },
    Start {
        key: "panel_corner",
        store: Store::Menu,
        values: &[
            ("top-left", "look.corner.top_left"),
            ("top-right", "look.corner.top_right"),
            ("bottom-left", "look.corner.bottom_left"),
            ("bottom-right", "look.corner.bottom_right"),
        ],
        first: Some("LARP_PANEL_CORNER"),
    },
    Start {
        key: "panel_opacity",
        store: Store::Menu,
        values: &[("50", "50%"), ("0", "0%"), ("25", "25%"), ("75", "75%"), ("100", "100%")],
        first: Some("LARP_PANEL_OPACITY"),
    },
    Start {
        key: "panel_color",
        store: Store::Menu,
        values: &[("black", "look.color.black"), ("plum", "look.color.plum"), ("graphite", "look.color.graphite"), ("navy", "look.color.navy"), ("petrol", "look.color.petrol"), ("forest", "look.color.forest"), ("wine", "look.color.wine"), ("violet", "look.color.violet"), ("brown", "look.color.brown"), ("midnight", "look.color.midnight")],
        first: Some("LARP_PANEL_COLOR"),
    },
    Start { key: "panel_small_detail", store: Store::Menu, values: ON_OFF, first: Some("LARP_PANEL_SMALL_DETAIL") },
    Start {
        key: "display_mode",
        store: Store::Menu,
        values: &[("windowed", "look.display.windowed"), ("borderless", "look.display.borderless")],
        first: Some("LARP_DISPLAY_MODE"),
    },
    Start { key: "stretch", store: Store::Menu, values: OFF_ON, first: Some("LARP_STRETCH") },
    Start {
        key: "stream_budget",
        store: Store::Menu,
        values: &[("", "menu.value.default"), ("2000", "2000 MB"), ("3000", "3000 MB"), ("4000", "4000 MB"), ("5000", "5000 MB"), ("6000", "6000 MB")],
        first: Some("--stream-budget"),
    },
    Start {
        key: "card_budget",
        store: Store::Menu,
        values: &[("", "menu.value.default"), ("4096", "4096 MB"), ("6144", "6144 MB"), ("8192", "8192 MB"), ("10240", "10240 MB"), ("12288", "12288 MB")],
        first: Some("--card-budget"),
    },
    Start {
        key: "graphics_preset",
        store: Store::Menu,
        values: &[
            ("performance", "menu.choice.performance"),
            ("restore", "look.preset.performance.restore"),
        ],
        first: None,
    },
];

/// Session effects use launcher defaults at every boot. Keep them out
/// of CLI profiles, exports and locked desktop menus.
pub(super) fn live_effect(key: &str) -> bool {
    matches!(key, "samogon_vrs" | "samogon_stability" | "samogon_pacing" | "samogon_frame_floor")
}

pub(super) fn visible_start(key: &str) -> Option<usize> {
    if live_effect(key) && (!cfg!(windows) || std::env::var("SAMOGON_MENU").as_deref() != Ok("1")) {
        return None;
    }
    if key == "samogon_pacing" && larp_gpu::pace_mode() == "custom" {
        return None;
    }
    start(key)
}

pub(super) fn start(key: &str) -> Option<usize> {
    STARTS.iter().position(|s| s.key == key)
}

/// A value's name as shown.
pub(super) fn name(text: &'static str) -> &'static str {
    larp_core::i18n::lookup(text).unwrap_or(text)
}

/// Query the same live values as the classic editor. Reading the file for
/// each draw would miss unsaved changes as well as the actual data path.
fn controls_value(key: &str) -> Option<String> {
    Some(match key {
        "sensitivity" => mouse::look_sensitivity().to_string(),
        "invert_y" => u8::from(mouse::look_invert_y()).to_string(),
        "wheel_invert" => u8::from(mouse::wheel_invert()).to_string(),
        "vehicle_auto_center" => mouse::vehicle_auto_center_mode().ini_value().to_owned(),
        _ => return None,
    })
}

pub(super) fn live_controls(i: usize) -> bool {
    STARTS[i].store == Store::Controls
}

fn set_control(key: &str, value: &str) -> Result<std::path::PathBuf, String> {
    match key {
        "sensitivity" => mouse::set_sensitivity(value.parse().map_err(|_| "invalid sensitivity")?),
        "invert_y" => mouse::set_invert_y(value == "1"),
        "wheel_invert" => mouse::set_wheel_invert(value == "1"),
        "vehicle_auto_center" => mouse::set_vehicle_auto_center_mode(
            mouse::AutoCenterMode::parse(value).ok_or("invalid auto center mode")?,
        ),
        _ => Err("unknown input setting".to_owned()),
    }
}

fn input_choice(key: &str, value: &str) -> Option<&'static str> {
    let v = value.trim().to_ascii_lowercase();
    Some(match (key, v.as_str()) {
        ("controls", "mnk" | "kbm" | "kb" | "mouse" | "keyboard") => "mnk",
        ("controls", "pad" | "controller" | "gamepad") => "pad",
        ("prompts", "xbox") => "xbox",
        ("prompts", "playstation" | "ps" | "dualsense") => "playstation",
        ("prompts", "keys" | "keycaps" | "keyboard" | "kb") => "keys",
        ("controls" | "prompts", _) => "auto",
        _ => return None,
    })
}

/// The index of a start option's value as kept (0, the default, when not kept).
pub(super) fn current(s: &State, i: usize) -> usize {
    if STARTS[i].key == "graphics_preset" {
        return usize::from(performance_backup_available(s));
    }
    let o = &STARTS[i];
    if o.key == "samogon_pacing" {
        let pace = larp_gpu::pace_mode();
        return o.values.iter().position(|v| v.0 == pace).unwrap_or(0);
    }
    if o.key == "samogon_frame_floor" {
        return larp_gpu::dlssfg::chance_target_mode();
    }
    if o.key == "samogon_stability" {
        return larp_gpu::stability_mode();
    }
    if o.key == "samogon_vrs" {
        return larp_gpu::surface_mode();
    }
    if o.key == "sdr_stripes" {
        return usize::from(larp_gpu::planes::repair_requested());
    }
    if o.key == "panel_shown" {
        // (What shows now: F9 changes it too.)
        return larp_gpu::overlay::perf::size() as usize;
    }
    if matches!(o.key, "controls" | "prompts") && fixed(i)
        && let Some(v) = o.first.and_then(|k| std::env::var(k).ok())
        && let Some(input) = input_choice(o.key, &v)
    {
        return o.values.iter().position(|v| v.0 == input).unwrap_or(0);
    }
    let kept = match o.store {
        Store::Menu => menu::value(s, o.key),
        Store::Controls => controls_value(o.key),
    };
    kept.and_then(|k| o.values.iter().position(|(v, _)| *v == k)).unwrap_or_else(|| default_of(o))
}

/// The value an option has when the file has none: the first, but for the panels' size, whose
/// default (100 %) is in the middle so that smaller sizes come before it.
fn default_of(o: &Start) -> usize {
    if o.key == "panel_scale" { o.values.iter().position(|(v, _)| *v == "100").unwrap_or(0) } else { 0 }
}

/// Whether what goes first (the environment, the command line) fixes the option.
pub(super) fn launch_preference(i: usize) -> bool {
    live_controls(i)
        && matches!(STARTS[i].key, "sensitivity" | "invert_y")
        && std::env::var("SAMOGON_MENU").as_deref() == Ok("1")
        && STARTS[i].first.is_some_and(|k| std::env::var_os(k).is_some_and(|v| !v.is_empty()))
}

pub(super) fn fixed(i: usize) -> bool {
    if launch_preference(i) {
        return false;
    }
    match STARTS[i].first {
        Some(first) if first.starts_with("--") => std::env::args().any(|a| a == first || a.starts_with(&format!("{first}="))),
        Some(var) => std::env::var_os(var).is_some_and(|v| !v.is_empty()) && !SET_BY_MENU.lock().unwrap_or_else(|e| e.into_inner()).contains(&var),
        None => false,
    }
}

/// The variables `larp run` set from the menu's file (not fixed by the user).
static SET_BY_MENU: Mutex<Vec<&'static str>> = Mutex::new(Vec::new());

/// Notes that `var` was set from the menu's file at the start.
pub fn set_by_menu(var: &'static str) {
    SET_BY_MENU.lock().unwrap_or_else(|e| e.into_inner()).push(var);
}

/// A start option set to its value `to` and kept.
pub(super) fn set(s: &mut State, i: usize, to: usize) {
    let o = &STARTS[i];
    let value = o.values[to].0;
    if live_effect(o.key) {
        match o.key {
            "samogon_vrs" => larp_gpu::set_surface_mode(to),
            "samogon_pacing" => larp_gpu::set_pace_mode(value),
            "samogon_stability" => larp_gpu::set_stability_mode(to),
            "samogon_frame_floor" => larp_gpu::dlssfg::set_chance_target_mode(to),
            _ => unreachable!(),
        }
        println!("settings       menu: {} -> {value}", o.key);
        return;
    }
    if o.key == "sdr_stripes" {
        larp_gpu::planes::ask_repair(to == 1);
        println!("settings       menu: sdr_stripes -> {value}");
        return;
    }
    if o.key == "panel_shown" {
        // At once and not kept: the panel at the start is `perf_overlay`'s.
        larp_gpu::overlay::perf::set_size(larp_gpu::overlay::perf::Size::of(to as u32));
        println!("settings       menu: panel_shown -> {}", name(o.values[to].1));
        return;
    }
    match o.store {
        Store::Menu => menu::set_value(s, o.key, (to != default_of(o) && !value.is_empty()).then_some(value)),
        Store::Controls => {
            match set_control(o.key, value) {
                Ok(_) => println!("settings       menu: {} -> {value}", o.key),
                Err(e) => {
                    s.menu.note = Some(larp_core::i18n::text("look.input.save_failed").to_owned());
                    println!("settings       menu: controls.ini not written ({e})");
                }
            }
            return;
        }
    }
    if o.key.starts_with("panel_") {
        // At once: the panels read it at their next painting.
        larp_gpu::overlay::panels::set(o.key, value);
        println!("settings       menu: {} -> {}", o.key, name(o.values[to].1));
        return;
    }
    if o.key == "display_mode" {
        // Also at once, as Alt+Enter does.
        let now = larp_gpu::set_borderless(value == "borderless");
        println!("settings       menu: display_mode -> {}{}", name(o.values[to].1), if now { "" } else { " at the next start" });
        return;
    }
    if o.key == "ds_trigger_strength" {
        crate::modules::gameinput::set_dualsense_trigger_intensity(value);
        println!("settings       menu: ds_trigger_strength -> {}", name(o.values[to].1));
        return;
    }
    if o.key == "ds_lightbar" {
        crate::modules::gameinput::set_dualsense_lightbar((value != "dynamic").then_some(value));
        println!("settings       menu: ds_lightbar -> {}", name(o.values[to].1));
        return;
    }
    if o.key == "ds_haptics" {
        let now = crate::modules::gameinput::set_dualsense_haptics(value);
        println!(
            "settings       menu: ds_haptics -> {}{}",
            name(o.values[to].1),
            if now { "" } else { " at the next start" }
        );
        return;
    }
    if o.key == "haptics_gain" {
        if let Ok(db) = value.parse::<f32>() {
            crate::modules::gameinput::set_dualsense_haptics_gain_db(db);
        }
        println!("settings       menu: haptics_gain -> {}", name(o.values[to].1));
        return;
    }
    println!("settings       menu: {} at the next start -> {}", o.key, name(o.values[to].1));
}

/// Alt+Enter switched the window (`larp_gpu::on_alt_enter`): the display
/// mode is kept as the menu's row keeps it, so the row shows what is on the
/// screen and the next start opens in it. Nothing is kept while the
/// environment or the command line fixes the option, as it goes first at the
/// next start anyway.
pub(super) fn alt_enter_switched(s: &mut State, borderless: bool) {
    let Some(i) = STARTS.iter().position(|o| o.key == "display_mode") else {
        return;
    };
    if fixed(i) {
        return;
    }
    let o = &STARTS[i];
    let wanted = if borderless { "borderless" } else { "windowed" };
    let to = o.values.iter().position(|(v, _)| *v == wanted).unwrap_or(0);
    if current(s, i) == to {
        return;
    }
    menu::set_value(s, o.key, (to != 0).then_some(o.values[to].0));
    println!("settings       Alt+Enter: display_mode -> {} (kept for the next start)", name(o.values[to].1));
}

const PERFORMANCE_SETTINGS: &[(&str, &str)] = &[
    ("upscaler_mode", "ultra performance"),
    ("texture_detail", "2 levels down"),
];
const PERFORMANCE_BACKUP_MARKER: &str = "performance_preset_backup";

fn performance_backup_key(key: &str) -> String {
    format!("{PERFORMANCE_BACKUP_MARKER}_{key}")
}

pub(super) fn performance_backup_available(s: &State) -> bool {
    menu::value(s, PERFORMANCE_BACKUP_MARKER).as_deref() == Some("1")
}

// The generic 1/3 preset exceeds ChanceScale's maximum output/input ratio
// of 2.7. Its lowest supported menu scale is 1/2. Keep the 0.9 cubic
// override locked through the opt.env guard below.
fn performance_value<'a>(key: &str, value: &'a str, chance: bool) -> &'a str {
    if chance && key == "upscaler_mode" { "performance" } else { value }
}

/// Apply only the two graphics options with a documented, direct performance
/// trade-off. Save their previous values in menu_style.ini for later restore.
pub(super) fn apply_performance_preset(s: &mut State) {
    let had_backup = performance_backup_available(s);
    let chance = larp_gpu::dlss::chance_selected();
    let targets: Vec<(usize, &str, super::Pick)> = PERFORMANCE_SETTINGS
        .iter()
        .filter_map(|&(key, value)| {
            let index = s.opts.iter().position(|o| o.def.key == key)?;
            let opt = &s.opts[index];
            if opt.env.is_some() {
                return None;
            }
            let value = performance_value(key, value, chance);
            Some((index, key, super::parse(opt.def, value)?))
        })
        .collect();

    if targets.is_empty() {
        s.menu.note = Some(larp_core::i18n::text("look.preset.performance.fixed").to_owned());
        return;
    }

    if !had_backup {
        for &(index, key, _) in &targets {
            let opt = &s.opts[index];
            let previous = opt.wanted.map_or_else(
                || "default".to_owned(),
                |i| opt.def.choices[i].text.to_owned(),
            );
            menu::set_value(s, &performance_backup_key(key), Some(&previous));
        }
        menu::set_value(s, PERFORMANCE_BACKUP_MARKER, Some("1"));
    }

    for (index, _, value) in targets {
        menu::change(s, index, value);
    }
    s.menu.note = Some(larp_core::i18n::text("look.preset.performance.applied").to_owned());
}

/// Restore the exact values captured before the first preset application.
pub(super) fn restore_performance_preset(s: &mut State) {
    if !performance_backup_available(s) {
        s.menu.note = Some(larp_core::i18n::text("look.preset.performance.no_backup").to_owned());
        return;
    }

    let previous: Vec<(usize, super::Pick)> = PERFORMANCE_SETTINGS
        .iter()
        .filter_map(|&(key, _)| {
            let value = menu::value(s, &performance_backup_key(key))?;
            let index = s.opts.iter().position(|o| o.def.key == key)?;
            Some((index, super::parse(s.opts[index].def, &value)?))
        })
        .collect();

    for (index, value) in previous {
        menu::change(s, index, value);
    }
    for &(key, _) in PERFORMANCE_SETTINGS {
        menu::set_value(s, &performance_backup_key(key), None);
    }
    menu::set_value(s, PERFORMANCE_BACKUP_MARKER, None);
    s.menu.note = Some(larp_core::i18n::text("look.preset.performance.restored").to_owned());
}

pub(super) fn toggle_performance_preset(s: &mut State) {
    if performance_backup_available(s) {
        restore_performance_preset(s);
    } else {
        apply_performance_preset(s);
    }
}

// ---------------------------------------------------------------- restart

/// Starts larp again with the same command line and ends this run. The
/// variables `larp run` set from the menu's file are left out, so the new
/// run reads that file again. False if the new run could not be started.
pub(super) fn restart() -> bool {
    #[cfg(windows)]
    if let Some(id) = std::env::var_os("SAMOGON_CLOSE_ID") {
        return id.to_str().is_some_and(crate::modules::lifecycle::desktop_restart);
    }
    let Ok(exe) = std::env::current_exe() else { return false };
    let mut cmd = std::process::Command::new(exe);
    cmd.args(std::env::args_os().skip(1));
    for var in SET_BY_MENU.lock().unwrap_or_else(|e| e.into_inner()).iter() {
        cmd.env_remove(var);
    }
    match cmd.spawn() {
        Ok(_) => {
            println!("settings       menu: restarting");
            crate::modules::gameinput::shutdown();
            std::process::exit(0);
        }
        Err(e) => {
            println!("settings       menu: restart not started ({e})");
            false
        }
    }
}

// ------------------------------------------------------------ shader heap

/// NVIDIA's shader heap for larp.exe as read at the start: none if it
/// could not be read (no NVIDIA driver), else the profile's size in MiB
/// (none: the driver's default, 512).
static HEAP: Mutex<Option<Option<u32>>> = Mutex::new(None);

/// The shader heap as `larp run` read it at the start; said in the log, as
/// device-removed reports need it (the driver's 512 MiB default is a known
/// cause of 0x887A0005, #2925).
pub fn shader_heap_is(read: Option<Option<u32>>) {
    if let Some(line) = heap_line(read) {
        println!("nvidia         {line}");
    }
    *HEAP.lock().unwrap_or_else(|e| e.into_inner()) = read;
}

/// The log's line for the heap read at the start (`None`: no NVIDIA driver,
/// nothing to say).
fn heap_line(read: Option<Option<u32>>) -> Option<String> {
    Some(match read? {
        None => "shader heap: 512 MiB, the driver's default (`larp nv-profile` raises it)".to_owned(),
        Some(mb) => format!("shader heap: {mb} MiB, from the driver profile"),
    })
}

pub(super) fn heap() -> Option<Option<u32>> {
    *HEAP.lock().unwrap_or_else(|e| e.into_inner())
}

/// The sizes `larp nv-profile` sets.
pub(super) const HEAPS: [u32; 2] = [1024, 2048];

/// The heap's size asked of `larp nv-profile` in this run, if any.
static ASKED: Mutex<Option<u32>> = Mutex::new(None);

pub(super) fn asked() -> Option<u32> {
    *ASKED.lock().unwrap_or_else(|e| e.into_inner())
}

#[link(name = "shell32")]
unsafe extern "system" {
    fn ShellExecuteW(
        hwnd: *mut std::ffi::c_void,
        verb: *const u16,
        file: *const u16,
        params: *const u16,
        dir: *const u16,
        show: i32,
    ) -> isize;
}

/// Runs `larp nv-profile --mb <mb>` as Administrator (Windows asks first)
/// for larp.exe and the title's executable. True if it was started.
pub(super) fn set_heap(mb: u32) -> bool {
    let Ok(exe) = std::env::current_exe() else { return false };
    let mut params = format!("nv-profile --mb {mb}");
    // `larp run <title exe> ...`: the title's executable by its name.
    if let Some(title) = std::env::args().nth(2).as_deref().and_then(|a| std::path::Path::new(a).file_name().map(|n| n.to_string_lossy().into_owned()))
        && title.to_ascii_lowercase().ends_with(".exe")
    {
        params.push_str(&format!(" --exe \"{title}\""));
    }
    let wide = |t: &str| t.encode_utf16().chain([0]).collect::<Vec<u16>>();
    let (verb, file, params) = (wide("runas"), wide(&exe.to_string_lossy()), wide(&params));
    // SAFETY: zero-ended strings that live through the call; no window.
    let r = unsafe { ShellExecuteW(std::ptr::null_mut(), verb.as_ptr(), file.as_ptr(), params.as_ptr(), std::ptr::null(), 0) };
    let started = r > 32;
    if started {
        *ASKED.lock().unwrap_or_else(|e| e.into_inner()) = Some(mb);
    }
    println!("settings       menu: shader heap {mb} MiB {}", if started { "asked as Administrator" } else { "not asked (refused)" });
    started
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The heap's size reaches the log at the start (#2925), and nothing is
    /// said without an NVIDIA driver.
    #[test]
    fn heap_line_says_the_size_and_nothing_without_an_nvidia_driver() {
        assert_eq!(heap_line(None), None);
        assert_eq!(
            heap_line(Some(None)).as_deref(),
            Some("shader heap: 512 MiB, the driver's default (`larp nv-profile` raises it)")
        );
        assert_eq!(heap_line(Some(Some(2048))).as_deref(), Some("shader heap: 2048 MiB, from the driver profile"));
    }

    #[test]
    fn sdr_filter_changes_live_without_writing_the_profile() {
        let mut s = State {
            path: std::path::PathBuf::new(),
            file: super::super::file::File::parse(""),
            opts: Vec::new(),
            menu: super::super::menu::Menu::default(),
            manager: None,
            live: true,
            applied: false,
        };
        let i = super::start("sdr_stripes").unwrap();
        let initial = super::current(&s, i);
        let before = s.file.text();
        for value in [1, 0, initial] {
            super::set(&mut s, i, value);
            assert_eq!(super::current(&s, i), value);
            assert_eq!(larp_gpu::planes::repair_requested(), value == 1);
            assert_eq!(s.file.text(), before);
        }
    }

    #[test]
    fn performance_preset_preserves_chancescale() {
        let scale = larp_game::settings::SETTINGS.iter().find(|s| s.key == "upscaler_mode").unwrap();
        let &(key, value) = PERFORMANCE_SETTINGS.iter().find(|(k, _)| *k == scale.key).unwrap();
        let pick = super::super::parse(scale, performance_value(key, value, true)).unwrap().unwrap();
        assert_eq!(scale.choices[pick].value, 0.5);
        assert_eq!(performance_value(key, value, false), "ultra performance");
        assert_eq!(performance_value("texture_detail", "2 levels down", true), "2 levels down");
    }

    #[test]
    fn performance_preset_only_uses_known_picture_settings() {
        for &(key, value) in PERFORMANCE_SETTINGS {
            let setting = larp_game::settings::SETTINGS
                .iter()
                .find(|setting| setting.key == key)
                .unwrap();
            assert_eq!(
                setting.page,
                larp_game::settings::Page::Picture,
                "{key} must remain a tested picture setting"
            );
            assert!(super::super::parse(setting, value).is_some(), "{key} must offer {value}");
        }
    }

    /// Alt+Enter keeps the mode it switched to in the menu's file, the way
    /// the menu's row does: borderless written, windowed (the default) taken
    /// out, and a switch to what is already kept writes nothing.
    #[test]
    fn alt_enter_keeps_the_display_mode_for_the_next_start() {
        if fixed(STARTS.iter().position(|o| o.key == "display_mode").expect("display_mode")) {
            return; // LARP_DISPLAY_MODE set where the tests run: the option is fixed
        }
        let dir = std::env::temp_dir().join(format!("larp-extra-alt-enter-{}", std::process::id()));
        std::fs::create_dir_all(&dir).expect("a scratch folder");
        let mut s = State {
            path: dir.join("settings.ini"),
            file: super::super::file::File::parse(""),
            opts: Vec::new(),
            menu: super::super::menu::Menu::default(),
            manager: None,
            live: false,
            applied: false,
        };
        let kept = |s: &State| menu::value(s, "display_mode");
        alt_enter_switched(&mut s, true);
        let after_on = kept(&s);
        let file_on = std::fs::read_to_string(dir.join("menu_style.ini")).unwrap_or_default();
        alt_enter_switched(&mut s, true);
        let after_again = kept(&s);
        alt_enter_switched(&mut s, false);
        let after_off = kept(&s);
        let file_off = std::fs::read_to_string(dir.join("menu_style.ini")).unwrap_or_default();
        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(after_on.as_deref(), Some("borderless"));
        assert!(file_on.contains("display_mode = borderless"), "{file_on:?}");
        assert_eq!(after_again.as_deref(), Some("borderless"));
        assert_eq!(after_off, None);
        assert!(!file_off.contains("display_mode"), "{file_off:?}");
    }

    #[test]
    fn input_modes_report_the_canonical_launcher_option() {
        for (key, aliases, canonical) in [
            ("controls", "mnk kbm kb keyboard mouse", "mnk"),
            ("controls", "pad gamepad controller", "pad"),
            ("prompts", "ps PlayStation dualsense", "playstation"),
            ("prompts", "keyboard KB keys keycaps", "keys"),
            ("prompts", "Xbox", "xbox"),
        ] {
            for alias in aliases.split_whitespace() {
                assert_eq!(input_choice(key, alias), Some(canonical));
                assert!(STARTS[start(key).unwrap()].values.iter().any(|v| v.0 == canonical));
            }
        }
        assert_eq!(input_choice("prompts", "unsupported"), Some("auto"));
        assert_eq!(input_choice("controls", ""), Some("auto"));
        assert_eq!(input_choice("invert_y", "0"), None);
    }

    #[test]
    #[ignore = "isolated launcher environment and a temporary controls.ini"]
    fn desktop_controls_share_the_mouse_and_binding_file() {
        let Some(dir) = std::env::var_os("SAMOGON_TEST_PREVIEW") else { return };
        let dir = std::path::PathBuf::from(dir);
        let path = dir.join("controls.ini");
        assert_eq!(std::env::var_os("LARP_CONTROLS_INI").as_deref(), Some(path.as_os_str()));
        std::fs::create_dir(&dir).unwrap();
        let base = "# kept\r\nmouse_sensitivity = 2\r\ninvert_y = 0\r\njump = E\r\nads_sensitivity = 0.25\r\n";
        let mut bytes = vec![0xFF, 0xFE];
        bytes.extend(base.encode_utf16().flat_map(u16::to_le_bytes));
        std::fs::write(&path, &bytes).unwrap();
        let settings = dir.join("settings.ini");
        std::fs::write(&settings, "").unwrap();
        std::fs::write(super::super::menu_path(&settings), "controls = pad\nprompts = xbox\n").unwrap();
        crate::settings::load(settings);
        let mut guard = crate::settings::state();
        let s = guard.as_mut().unwrap();
        assert_eq!(mouse::controls_path(), path);
        for (name, value, locked) in [
            ("controls", "mnk", true), ("prompts", "keys", true),
            ("sensitivity", "1.25", false), ("invert_y", "1", false),
        ] {
            let id = start(name).unwrap();
            assert_eq!(fixed(id), locked);
            assert_eq!(STARTS[id].values[current(s, id)].0, value, "{name}");
        }
        assert_eq!(std::fs::read(&path).unwrap(), bytes);
        for (key, value) in [("sensitivity", "1.5"), ("invert_y", "0"), ("wheel_invert", "1"), ("vehicle_auto_center", "auto")] {
            let id = start(key).unwrap();
            let at = STARTS[id].values.iter().position(|v| v.0 == value).unwrap();
            set(s, id, at);
            assert_eq!(current(s, id), at);
        }
        assert_eq!(mouse::look_sensitivity(), 1.5);
        let (button, saved_at) = mouse::rebind_control("flight_pitch_up", b'O').unwrap();
        assert_eq!(saved_at, path);
        let text = std::fs::read_to_string(&path).unwrap();
        let ini = mouse::parse_ini_text(&text);
        for (name, value) in [
            ("sensitivity", "1.50"), ("invert_y", "0"), ("wheel_invert", "1"),
            ("jump", "E"), ("ads_sensitivity", "0.25"), ("vehicle_auto_center", "auto"),
            ("flight_pitch_up", button.as_str()),
        ] {
            assert_eq!(ini.get(name).map(String::as_str), Some(value), "{name}");
        }
        assert!(text.contains("# kept"));
        assert!(!ini.contains_key("mouse_sensitivity"));
        let external = format!("{text}# freshly edited elsewhere\n");
        std::fs::write(&path, &external).unwrap();
        assert!(mouse::set_wheel_invert(false).is_err());
        assert_eq!(std::fs::read_to_string(&path).unwrap(), external);
    }

    #[test]
    fn every_start_option_has_a_default_first_and_distinct_values() {
        for o in STARTS {
            let mut seen: Vec<&str> = Vec::new();
            for (v, _) in o.values {
                assert!(!seen.contains(v), "{}: {v} twice", o.key);
                seen.push(v);
            }
        }
    }
}
