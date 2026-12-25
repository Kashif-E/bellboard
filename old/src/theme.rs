//! Every colour in the app, in its two looks and in light and dark.
//!
//! Clean is greys, with amber as the only colour. Bell board is the painted board of an old house:
//! sculleries were painted blue because flies were thought to avoid it, and the bells were brass.
//! In both, the warm colour only ever means "a session needs you".

use alacritty_terminal::vte::ansi::Rgb;
use gpui::{Hsla, WindowAppearance, rgb, rgba};

#[derive(Clone, Copy, PartialEq, Eq, Debug, Default, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Look {
    #[default]
    Clean,
    Board,
}

impl Look {
    pub fn other(self) -> Self {
        match self {
            Look::Clean => Look::Board,
            Look::Board => Look::Clean,
        }
    }
}

#[derive(Clone, Copy, PartialEq)]
pub struct Theme {
    pub look: Look,
    pub dark: bool,
    pub font: &'static str,
    pub stage: Hsla,
    pub sidebar: Hsla,
    pub raised: Hsla,
    pub ink: Hsla,
    pub ink_2: Hsla,
    pub ink_3: Hsla,
    pub line: Hsla,
    pub hover: Hsla,
    pub selected: Hsla,
    pub amber: Hsla,
    pub amber_ink: Hsla,
    pub amber_wash: Hsla,
    pub scrim: Hsla,
    pub shadow: Hsla,
}

impl Theme {
    pub fn of(look: Look, appearance: WindowAppearance) -> Self {
        let dark = matches!(appearance, WindowAppearance::Dark | WindowAppearance::VibrantDark);
        match (look, dark) {
            (Look::Clean, false) => Self::light(),
            (Look::Clean, true) => Self::dark(),
            (Look::Board, false) => Self::board_light(),
            (Look::Board, true) => Self::board_dark(),
        }
    }

    fn board_light() -> Self {
        Self {
            look: Look::Board,
            font: "Gill Sans",
            stage: rgb(0xfbfcfb).into(),
            sidebar: rgb(0xb4c8d0).into(),
            ink: rgb(0x14262e).into(),
            ink_2: rgb(0x35505b).into(),
            ink_3: rgb(0x5a7480).into(),
            line: rgba(0x14262e26).into(),
            hover: rgba(0xffff_ff4d).into(),
            selected: rgb(0xfbfcfb).into(),
            amber: rgb(0xd9a93c).into(),
            amber_ink: rgb(0x6b4300).into(),
            amber_wash: rgb(0xfff3d1).into(),
            ..Self::light()
        }
    }

    fn board_dark() -> Self {
        Self {
            look: Look::Board,
            font: "Gill Sans",
            stage: rgb(0x14212a).into(),
            sidebar: rgb(0x1f323c).into(),
            raised: rgb(0x2a414d).into(),
            ink: rgb(0xeaf1f3).into(),
            ink_2: rgb(0xa9bdc6).into(),
            ink_3: rgb(0x7e97a2).into(),
            line: rgba(0xeaf1_f31f).into(),
            amber: rgb(0xe0b354).into(),
            amber_ink: rgb(0xf5d48c).into(),
            amber_wash: rgba(0xe0b3_5430).into(),
            ..Self::dark()
        }
    }

    /// The bellhop's colours. His Clean uniform has no warm colour in it until he rings.
    pub fn pixel(&self, ch: char, ringing: bool) -> Option<Hsla> {
        let clean = self.look == Look::Clean;
        let coat = if clean { if self.dark { 0x7b8396 } else { 0x3a3f4b } } else { 0x8e2f2a };
        let shade = if clean { if self.dark { 0x646b7c } else { 0x2b2f39 } } else { 0x6e211e };
        let trim = if !clean { 0xd9ae4f } else if ringing { 0xff9500 } else { 0xc9ced8 };
        let trousers = match (clean, self.dark) {
            (true, false) => 0x2b2f39,
            (true, true) => 0x5a6070,
            (false, false) => 0x22343d,
            (false, true) => 0x4d6874,
        };
        let value = match ch {
            'H' | 'U' => coat,
            'u' => shade,
            'h' | 'B' => trim,
            'R' => 0x5a3b2a,
            'S' => 0xf6cba4,
            'P' => 0xf0a58c,
            'E' => 0x1d1d1f,
            'M' => 0xb5503f,
            'W' => if self.dark || !clean { 0xffffff } else { 0xe4e7ec },
            'T' => trousers,
            'K' => if self.dark { 0x0c0d10 } else { 0x15161a },
            'C' => 0xa9713f,
            'c' => 0x6f4522,
            'L' => if clean { 0xff9500 } else { 0xd9a93c },
            'l' => if clean { 0xb56200 } else { 0x8c6718 },
            'z' => return Some(self.ink_3),
            _ => return None,
        };
        Some(rgb(value).into())
    }

    pub fn light() -> Self {
        Self {
            look: Look::Clean,
            font: ".SystemUIFont",
            dark: false,
            stage: rgb(0xffffff).into(),
            sidebar: rgba(0xf3f4f6d9).into(),
            raised: rgb(0xffffff).into(),
            ink: rgb(0x1d1d1f).into(),
            ink_2: rgb(0x62626a).into(),
            ink_3: rgb(0x8a8a92).into(),
            line: rgba(0x0000_0014).into(),
            hover: rgba(0x0000_000a).into(),
            selected: rgba(0x0000_0012).into(),
            amber: rgb(0xff9500).into(),
            amber_ink: rgb(0x9a5200).into(),
            amber_wash: rgba(0xff950024).into(),
            scrim: rgba(0x1d1d1f2e).into(),
            shadow: rgba(0x0000_002e).into(),
        }
    }

    pub fn dark() -> Self {
        Self {
            look: Look::Clean,
            font: ".SystemUIFont",
            dark: true,
            stage: rgb(0x1b1b1d).into(),
            sidebar: rgba(0x27272ad9).into(),
            raised: rgb(0x2c2c2f).into(),
            ink: rgb(0xf5f5f7).into(),
            ink_2: rgb(0xa9a9b0).into(),
            ink_3: rgb(0x7f7f87).into(),
            line: rgba(0xffff_ff17).into(),
            hover: rgba(0xffff_ff0d).into(),
            selected: rgba(0xffff_ff1a).into(),
            amber: rgb(0xffa21f).into(),
            amber_ink: rgb(0xffbd5c).into(),
            amber_wash: rgba(0xffa21f26).into(),
            scrim: rgba(0x0000_0073).into(),
            shadow: rgba(0x0000_008c).into(),
        }
    }

    /// Highlight for sheets, where Bell board's own white plate would vanish.
    pub fn selected_on_raised(&self) -> Hsla {
        self.ink.opacity(if self.dark { 0.12 } else { 0.07 })
    }

    pub fn terminal_foreground(&self) -> Rgb {
        if self.dark { hex(0xe6e6ea) } else { hex(0x1d1d1f) }
    }

    pub fn terminal_background(&self) -> Rgb {
        match (self.look, self.dark) {
            (Look::Clean, false) => hex(0xffffff),
            (Look::Clean, true) => hex(0x1b1b1d),
            (Look::Board, false) => hex(0xfbfcfb),
            (Look::Board, true) => hex(0x14212a),
        }
    }

    pub fn selection(&self) -> Hsla {
        if self.dark { rgba(0x5e8bd66b).into() } else { rgba(0x8ab4f866).into() }
    }

    /// The 256 colours a program can ask for by number.
    pub fn indexed(&self, index: usize) -> Rgb {
        const LIGHT: [u32; 16] = [
            0x1d1d1f, 0xc2291d, 0x1f7a3a, 0x8f6200, 0x1f5fc4, 0x9a3aa8, 0x0b7285, 0x6e6e76,
            0x86868e, 0xd93a2b, 0x2b9348, 0xa87400, 0x3478e5, 0xb452c4, 0x138aa0, 0x3a3a3e,
        ];
        const DARK: [u32; 16] = [
            0x3a3a3e, 0xff6b60, 0x5fd07f, 0xe9bd55, 0x74a8ff, 0xd58be2, 0x62cfe0, 0xd2d2d7,
            0x86868e, 0xff8a80, 0x86e29f, 0xf6d27c, 0x9cc2ff, 0xe5abef, 0x8ee0ed, 0xffffff,
        ];
        match index {
            0..=15 => hex(if self.dark { DARK[index] } else { LIGHT[index] }),
            16..=231 => {
                let level = |n: usize| if n == 0 { 0 } else { (55 + 40 * n) as u8 };
                let n = index - 16;
                Rgb { r: level(n / 36), g: level(n / 6 % 6), b: level(n % 6) }
            }
            232..=255 => {
                let grey = (8 + 10 * (index - 232)) as u8;
                Rgb { r: grey, g: grey, b: grey }
            }
            257 => self.terminal_background(),
            _ => self.terminal_foreground(),
        }
    }
}

fn hex(value: u32) -> Rgb {
    Rgb { r: (value >> 16) as u8, g: (value >> 8) as u8, b: value as u8 }
}

pub fn to_hsla(color: Rgb) -> Hsla {
    rgb(((color.r as u32) << 16) | ((color.g as u32) << 8) | color.b as u32).into()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn luminance(color: Hsla) -> f32 {
        let c = color.to_rgb();
        let channel = |v: f32| if v <= 0.03928 { v / 12.92 } else { ((v + 0.055) / 1.055).powf(2.4) };
        0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b)
    }

    fn contrast(a: Hsla, b: Hsla) -> f32 {
        let (a, b) = (luminance(a), luminance(b));
        (a.max(b) + 0.05) / (a.min(b) + 0.05)
    }

    #[test]
    fn words_are_readable_in_both_appearances() {
        for theme in [Theme::light(), Theme::dark(), Theme::board_light(), Theme::board_dark()] {
            let sidebar = theme.stage.blend(theme.sidebar);
            let row = sidebar.blend(theme.amber_wash);
            assert_eq!(theme.stage.to_rgb(), to_hsla(theme.terminal_background()).to_rgb());
            for surface in [theme.stage, sidebar, sidebar.blend(theme.selected)] {
                assert!(contrast(theme.ink, surface) > 7.0);
                assert!(contrast(theme.ink_2, surface) > 4.5, "{}", contrast(theme.ink_2, surface));
            }
            assert!(contrast(theme.amber_ink, row) > 4.5, "{}", contrast(theme.amber_ink, row));
            for index in 1..7 {
                let color = to_hsla(theme.indexed(index));
                assert!(contrast(color, theme.stage) > 4.5, "colour {index}");
            }
        }
    }

    #[test]
    fn numbered_colours_follow_the_standard_cube() {
        let theme = Theme::light();
        assert_eq!(theme.indexed(16), Rgb { r: 0, g: 0, b: 0 });
        assert_eq!(theme.indexed(231), Rgb { r: 255, g: 255, b: 255 });
        assert_eq!(theme.indexed(208), Rgb { r: 255, g: 135, b: 0 });
        assert_eq!(theme.indexed(244), Rgb { r: 128, g: 128, b: 128 });
    }
}
