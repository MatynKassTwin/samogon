//! Desktop-only groups of title settings. A selection seeds individual F10
//! options, without rewriting the profile or changing CLI defaults. Keep the
//! original choice indices and validation in one place (the settings table).
use super::{Opt, parse};

type Group = &'static [(&'static str, &'static str)];

const TERRAIN: Group = &[
    ("tessellation", "low"),
    ("tree_tessellation_enabled", "off"),
    ("pom_quality", "low"),
];
const WATER: Group = &[
    ("water_reflection_res_x", "256"),
    ("water_reflection_res_y", "128"),
    ("water_surface_wave_sim_quality", "low"),
    ("water_tessellation_quality", "low"),
    ("water_lighting_quality", "low"),
    ("water_simulation_quality", "low"),
];
const SHADOWS: Group = &[
    ("directional_screen_space_shadow_quality", "0"),
    ("world_height_shadow_quality", "0"),
    ("shadow_alpha_shadow_quality", "low"),
    ("shadow_alpha_tinted_shadows", "off"),
    ("volumetrics_raymarch_resolution_unclamped", "off"),
];
const STREAM: Group = &[
    ("texture_streaming_quality", "low"),
    ("texture_distance_all", "0.5"),
    ("texture_distance_distant", "0.5"),
];

fn choose(key: &str, choice: &str) -> Group {
    match (key, choice) {
        ("SAMOGON_TERRAIN", "low") => TERRAIN,
        ("SAMOGON_SHADOWS", "low") => SHADOWS,
        ("SAMOGON_WATER", "low" | "simple") => WATER,
        ("SAMOGON_TEXTURE_RANGE", "low") => STREAM,
        _ => &[],
    }
}

fn override_value(opts: &mut [Opt], key: &str, text: &str) -> bool {
    let Some(o) = opts.iter_mut().find(|o| o.def.key == key) else {
        return false;
    };
    if o.env.is_some() {
        return false;
    }
    let Some(Some(i)) = parse(o.def, text) else {
        return false;
    };
    o.env = Some((o.def.choices[i].text.to_owned(), o.def.choices[i].value));
    true
}

const GROUPS: &[&str] = &[
    "SAMOGON_TERRAIN",
    "SAMOGON_SHADOWS",
    "SAMOGON_WATER",
    "SAMOGON_TEXTURE_RANGE",
];

fn apply(opts: &mut [Opt], key: &str, choice: &str) -> usize {
    let mut count = 0;
    for &(k, v) in choose(key, choice) {
        count += usize::from(override_value(opts, k, v));
    }
    let one = match (key, choice) {
        ("SAMOGON_WATER", "simple") => Some(("water_reflection_ssr", "off")),
        ("SAMOGON_TEXTURE_STEPS", "1" | "2" | "5" | "10" | "20") => {
            Some(("texture_upgrades_a_frame", choice))
        }
        _ => None,
    };
    if let Some((k, v)) = one {
        count += usize::from(override_value(opts, k, v));
    }
    count
}

pub(super) fn configure(opts: &mut [Opt]) {
    if !matches!(std::env::var("SAMOGON_MENU").as_deref(), Ok("0" | "1")) {
        return;
    }
    for &key in GROUPS.iter().chain(["SAMOGON_TEXTURE_STEPS"].iter()) {
        if let Ok(choice) = std::env::var(key) {
            let count = apply(opts, key, &choice);
            if count != 0 {
                tracing::info!("Samogon world: {key}={choice}, {count} settings");
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::settings::{SETTINGS, seed_menu};
    fn options() -> Vec<Opt> {
        SETTINGS
            .iter()
            .map(|def| Opt {
                def,
                wanted: None,
                running: None,
                queued: None,
                title: None,
                env: None,
            })
            .collect()
    }
    #[test]
    fn all_desktop_groups_match_the_existing_choices_and_stay_editable() {
        let mut opts = options();
        for (key, choice, n) in [
            ("SAMOGON_TERRAIN", "low", TERRAIN.len()),
            ("SAMOGON_WATER", "simple", WATER.len() + 1),
            ("SAMOGON_SHADOWS", "low", SHADOWS.len()),
            ("SAMOGON_TEXTURE_RANGE", "low", STREAM.len()),
            ("SAMOGON_TEXTURE_STEPS", "5", 1),
        ] {
            assert_eq!(apply(&mut opts, key, choice), n, "{key}");
        }
        let mut changed = 0;
        for o in &mut opts {
            if let Some((_, v)) = o.env.as_ref() {
                let v = *v;
                seed_menu(o, true);
                assert!(o.env.is_none(), "{}", o.def.key);
                o.running = o.wanted;
                assert_eq!(o.written(), Some(v));
                changed += 1;
            }
        }
        assert_eq!(
            changed,
            TERRAIN.len() + WATER.len() + SHADOWS.len() + STREAM.len() + 2
        );
    }
    #[test]
    fn untouched_by_default_and_explicit_overrides_always_win() {
        let mut opts = options();
        for &key in GROUPS {
            assert_eq!(apply(&mut opts, key, "file"), 0);
            assert_eq!(apply(&mut opts, key, "bad"), 0);
        }
        for steps in ["0", "-1", "3", "40", "file", ""] {
            assert_eq!(apply(&mut opts, "SAMOGON_TEXTURE_STEPS", steps), 0);
        }
        assert_eq!(apply(&mut opts, "SAMOGON_WATER", "low"), WATER.len());
        assert!(
            opts.iter()
                .find(|o| o.def.key == "water_reflection_ssr")
                .unwrap()
                .env
                .is_none()
        );
        assert!(override_value(&mut opts, "texture_upgrades_a_frame", "2"));
        assert_eq!(apply(&mut opts, "SAMOGON_TEXTURE_STEPS", "10"), 0);
        let x = opts
            .iter_mut()
            .find(|o| o.def.key == "texture_upgrades_a_frame")
            .unwrap();
        seed_menu(x, false);
        assert!(x.env.is_some());
        assert_eq!(x.written(), Some(2.0));
    }
}
