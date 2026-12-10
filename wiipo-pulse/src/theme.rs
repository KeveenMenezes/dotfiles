//! Colors. `bin/theme` writes the theme name to ~/.cache/wiipo-pulse/theme; the panel watches the
//! file (kqueue, see events.rs), so a switch shows up live. The palette is defined in prom-wiki colors and translated
//! to the other themes through the same tables `theme` uses (themes/<theme>/map.tsv, embedded at
//! build time), so the panel always matches the rest of the terminal.

use ratatui::style::Color;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Palette {
    pub fg: Color,
    pub muted: Color,
    pub dim: Color,
    pub border: Color,
    pub ok: Color,
    pub warn: Color,
    pub fail: Color,
    pub accent: Color,
    pub info: Color,
}

// prom-wiki hex for each role
const BASE: [&str; 9] = ["#cccccc", "#888888", "#6b6b6b", "#444444", "#98c379", "#ffc066", "#f44747", "#ff9e3b", "#29b8db"];

fn map_for(theme: &str) -> Option<&'static str> {
    match theme {
        "catppuccin" => Some(include_str!("../../themes/catppuccin/map.tsv")),
        "kanagawa" => Some(include_str!("../../themes/kanagawa/map.tsv")),
        "gruvbox" => Some(include_str!("../../themes/gruvbox/map.tsv")),
        _ => None,
    }
}

/// The canonical name: the four with a palette; anything else (prometheus, zenwritten, empty) is prom-wiki.
pub fn canonical(name: &str) -> &'static str {
    match name.trim() {
        "catppuccin" => "catppuccin",
        "kanagawa" => "kanagawa",
        "gruvbox" => "gruvbox",
        _ => "prom-wiki",
    }
}

pub fn palette(name: &str) -> Palette {
    let map = map_for(canonical(name));
    let c: Vec<Color> = BASE
        .iter()
        .map(|base| {
            let hex = map
                .and_then(|m| {
                    m.lines().find_map(|l| {
                        let mut it = l.split('\t');
                        let from = it.next()?;
                        from.eq_ignore_ascii_case(base).then(|| it.next()).flatten()
                    })
                })
                .unwrap_or(base);
            parse_hex(hex).unwrap_or(Color::Reset)
        })
        .collect();
    Palette { fg: c[0], muted: c[1], dim: c[2], border: c[3], ok: c[4], warn: c[5], fail: c[6], accent: c[7], info: c[8] }
}

fn parse_hex(s: &str) -> Option<Color> {
    let h = s.trim().strip_prefix('#')?;
    if h.len() != 6 {
        return None;
    }
    let v = u32::from_str_radix(h, 16).ok()?;
    Some(Color::Rgb((v >> 16) as u8, (v >> 8) as u8, v as u8))
}

/// Reads the theme file; a missing file means prom-wiki.
pub fn current() -> String {
    std::fs::read_to_string(crate::config::theme_file()).map(|s| canonical(&s).to_string()).unwrap_or_else(|_| "prom-wiki".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn palettes() {
        let p = palette("prom-wiki");
        assert_eq!(p.ok, Color::Rgb(0x98, 0xc3, 0x79));
        assert_eq!(palette("zenwritten"), p);
        assert_eq!(palette("prometheus"), p);
        // the tables give each theme its own colors, every role resolved
        for t in ["catppuccin", "kanagawa", "gruvbox"] {
            let q = palette(t);
            assert_ne!(q, p, "{t}");
            for c in [q.fg, q.muted, q.dim, q.border, q.ok, q.warn, q.fail, q.accent, q.info] {
                assert!(matches!(c, Color::Rgb(..)), "{t}: {c:?}");
            }
        }
        assert_eq!(palette("catppuccin").ok, Color::Rgb(0xa6, 0xe3, 0xa1));
        assert_eq!(palette("gruvbox\n").fail, Color::Rgb(0xfb, 0x49, 0x34));
    }
}
