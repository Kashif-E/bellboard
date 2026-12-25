//! Puts the pixel people on the screen.

use crate::guest::{self, Act, Guest};
use crate::sprite::{self, Pose};
use crate::theme::Theme;
use gpui::prelude::*;
use gpui::*;

/// One quad for each run of a colour, so a figure costs a few dozen quads and not hundreds.
fn pixels<const W: usize, const H: usize>(
    art: [[char; W]; H],
    pixel: f32,
    color: impl Fn(char) -> Option<Hsla> + 'static,
) -> impl IntoElement {
    canvas(
        |_, _, _| {},
        move |bounds, _, window, _| {
            for (y, row) in art.iter().enumerate() {
                let mut x = 0;
                while x < W {
                    let start = x;
                    while x < W && row[x] == row[start] {
                        x += 1;
                    }
                    let Some(color) = color(row[start]) else { continue };
                    let corner = point(px(start as f32 * pixel), px(y as f32 * pixel));
                    let area = size(px((x - start) as f32 * pixel), px(pixel));
                    window.paint_quad(fill(Bounds::new(bounds.origin + corner, area), color));
                }
            }
        },
    )
    .w(px(W as f32 * pixel))
    .h(px(H as f32 * pixel))
    .flex_none()
}

pub fn bellhop(pose: Pose, tick: u64, theme: Theme) -> impl IntoElement {
    pixels(sprite::draw(pose, tick), 3.0, move |ch| theme.pixel(ch, pose == Pose::Ring))
}

pub fn guest(guest: Guest, act: Act, tick: u64, dark: bool) -> impl IntoElement {
    let faded = if act == Act::Sleep { 0.6 } else { 1.0 };
    pixels(guest::draw(guest, act, tick), 2.0, move |ch| {
        // Black headphones would vanish on a dark board.
        let color = if ch == 'K' && dark { Some(0xd5dae3) } else { guest.color(ch) };
        color.map(|color| Hsla::from(rgb(color)).opacity(faded))
    })
}
