//! The guests: one small character for every session, always the same one for the same project, so
//! a session can be known by its face before its name is read.

use serde::{Deserialize, Serialize};
use std::path::Path;

pub const WIDTH: usize = 16;
pub const HEIGHT: usize = 18;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    Cat,
    Rabbit,
    Bear,
    Frog,
    Robot,
    Ghost,
    Dog,
    Fox,
}

const KINDS: [Kind; 8] =
    [Kind::Cat, Kind::Rabbit, Kind::Bear, Kind::Frog, Kind::Robot, Kind::Ghost, Kind::Dog, Kind::Fox];
const COATS: [(u32, u32); 8] = [
    (0x3f6fb5, 0x2f5590),
    (0x3f8f6b, 0x2f7054),
    (0x8a4f9e, 0x6c3b7d),
    (0xb8433f, 0x923230),
    (0x2f8a96, 0x226b75),
    (0x46528a, 0x363f6c),
    (0xc7638a, 0xa34c6e),
    (0x727c3a, 0x59612c),
];

#[derive(Clone, Copy, PartialEq, Eq, Debug, Serialize, Deserialize)]
#[serde(transparent)]
pub struct Guest(u8);

impl Guest {
    /// The project decides who comes. If that one is already staying, the next in line does.
    pub fn choose(folder: &Path, staying: &[Guest]) -> Self {
        let hash = folder.to_string_lossy().bytes().fold(0xcbf2_9ce4_8422_2325_u64, |hash, byte| {
            (hash ^ byte as u64).wrapping_mul(0x0100_0000_01b3)
        });
        let first = (hash >> 32) as u8 % 64;
        let kind_taken = |guest: Guest| staying.iter().any(|other| other.kind() == guest.kind());
        let near = |step: u8| Guest((first + step) % 64);
        (0..8)
            .map(near)
            .find(|guest| !kind_taken(*guest))
            .or_else(|| (0..64).map(near).find(|guest| !staying.contains(guest)))
            .unwrap_or(Guest(first))
    }

    pub fn kind(self) -> Kind {
        KINDS[self.0 as usize % 8]
    }

    pub fn color(self, ch: char) -> Option<u32> {
        // Stepping to the next guest changes the coat as well as the animal.
        let coat = COATS[(self.0 as usize / 8 + self.0 as usize % 8 * 3) % 8];
        let (fur, shade, pale) = match self.kind() {
            Kind::Cat => (0x8f96a3, 0x6f7683, 0xe9ecf1),
            Kind::Rabbit => (0xead8cd, 0xc7b0a2, 0xffffff),
            Kind::Bear => (0x8a6046, 0x6b4833, 0xdcbd9f),
            Kind::Frog => (0x79b356, 0x5a8f3c, 0xdcefc6),
            Kind::Robot => (0xb4c0cc, 0x8593a1, 0x2a3642),
            Kind::Ghost => (0xc6c0ee, 0xa39bd8, 0xffffff),
            Kind::Dog => (0xe6cfa8, 0x9a6d45, 0xfff6e6),
            Kind::Fox => (0xb8573a, 0x8f3f28, 0xf8ebe0),
        };
        Some(match ch {
            'F' => fur,
            'f' => shade,
            'p' => pale,
            'E' => if self.kind() == Kind::Robot { 0x7ff0d8 } else { 0x1b1b20 },
            'N' => 0x4a3230,
            'i' => 0xe79a9a,
            'U' => coat.0,
            'u' => coat.1,
            'G' => 0xc8ccd4,
            'g' => 0x8f95a1,
            'K' => 0x2a2b31,
            'Z' => 0x8a8a92,
            _ => return None,
        })
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Act {
    /// Waiting for your next word.
    Rest,
    /// At the laptop.
    Work,
    /// Needs you: waves.
    Wave,
    /// Just finished: both arms up.
    Cheer,
    /// Hearing you speak: headphones on.
    Listen,
    Sleep,
}

pub type Canvas = [[char; WIDTH]; HEIGHT];

fn stamp(canvas: &mut Canvas, rows: &[&str], left: i32, top: i32) {
    for (y, row) in rows.iter().enumerate() {
        for (x, ch) in row.chars().enumerate() {
            let (x, y) = (left + x as i32, top + y as i32);
            if ch != '.' && (0..WIDTH as i32).contains(&x) && (0..HEIGHT as i32).contains(&y) {
                canvas[y as usize][x as usize] = ch;
            }
        }
    }
}

const HEAD: [&str; 7] =
    [".FFFFFFFF.", "FFFFFFFFFF", "FFFFFFFFFF", "FFFFFFFFFF", "FFFFFFFFFF", "FFFFFFFFFF", ".FFFFFFFF."];

pub fn draw(guest: Guest, act: Act, tick: u64) -> Canvas {
    let mut canvas = [['.'; WIDTH]; HEIGHT];
    let kind = guest.kind();
    let beat = tick.is_multiple_of(2);
    let hop = i32::from(matches!(act, Act::Wave | Act::Cheer) && beat);
    let nod = match act {
        Act::Rest => i32::from(tick % 12 >= 6),
        Act::Listen => i32::from(beat),
        Act::Sleep => 2,
        _ => 0,
    };
    let (left, body) = (3, 11 - hop);
    let head = 4 - hop + nod;

    // Body and feet. A ghost has a hem instead.
    stamp(&mut canvas, &["UUUuuUUU", "UUUUUUUU", "UUUUUUUU", "UUUUUUUU", "uuuuuuuu"], left + 1, body);
    if kind == Kind::Ghost {
        let hem = if beat || act == Act::Sleep { "F.FF.FF." } else { ".FF.FF.F" };
        stamp(&mut canvas, &["FFFFFFFF", hem], left + 1, body + 5);
    } else {
        stamp(&mut canvas, &["fff..fff"], left + 1, 17 - hop);
        stamp(&mut canvas, &["FF....FF"], left + 1, 16 - hop);
    }

    // Head, and what makes each of them who they are.
    stamp(&mut canvas, &HEAD, left, head);
    let ears: &[&str] = match kind {
        Kind::Cat => &["F........F", "FF......FF", "FiF....FiF"],
        Kind::Fox => &["f........f", "Ff......fF", "FpF....FpF"],
        Kind::Rabbit => &["..FF..FF..", "..Fi..iF..", "..Fi..iF..", "..FF..FF.."],
        Kind::Bear => &[".FF....FF.", "FiF....FiF"],
        Kind::Frog => &[".FFF..FFF.", ".FFF..FFF."],
        Kind::Robot => &["....ii....", "....gg....", "....gg...."],
        Kind::Ghost => &["..FFFFFF.."],
        Kind::Dog => &[],
    };
    stamp(&mut canvas, ears, left, head + 1 - ears.len() as i32);
    match kind {
        Kind::Dog => {
            stamp(&mut canvas, &["ff", "ff", "ff", "ff", ".f"], left - 1, head + 1);
            stamp(&mut canvas, &["ff", "ff", "ff", "ff", "f."], left + 9, head + 1);
            stamp(&mut canvas, &["pppp", "pppp"], left + 3, head + 5);
        }
        Kind::Bear | Kind::Rabbit => stamp(&mut canvas, &["pppp", "pppp"], left + 3, head + 5),
        Kind::Cat => stamp(&mut canvas, &["pp..pp"], left + 2, head + 6),
        Kind::Fox => stamp(&mut canvas, &["pp......pp", "ppp....ppp", ".pppppppp."], left, head + 4),
        Kind::Robot => stamp(&mut canvas, &["pppppppp", "pppppppp", "pppppppp"], left + 1, head + 2),
        Kind::Frog | Kind::Ghost => {}
    }

    // Eyes: the frog's sit up on its head.
    let (eyes_x, eyes_y) = match kind {
        Kind::Frog => (left + 2, head - 1),
        _ => (left + 2, head + 3),
    };
    let glance = if act == Act::Work { [0, 0, 1, 1][(tick / 2 % 4) as usize] } else { 0 };
    let shut = act == Act::Sleep || (act == Act::Rest && tick % 17 == 9);
    let eyes: &[&str] = match act {
        Act::Cheer => &[".E..E.", "E....E"],
        _ if shut => &["......", "EE..EE"],
        _ => &["E....E", "E....E"],
    };
    stamp(&mut canvas, eyes, eyes_x + glance - i32::from(shut && kind == Kind::Frog), eyes_y);

    let open = matches!(act, Act::Wave | Act::Cheer);
    match (kind, open) {
        (Kind::Robot, _) => stamp(&mut canvas, &["gggg"], left + 3, head + 6),
        (Kind::Frog, true) => stamp(&mut canvas, &["NNNN", ".ii."], left + 3, head + 4),
        (Kind::Frog, false) => stamp(&mut canvas, &["N....N", ".NNNN."], left + 2, head + 3),
        (Kind::Ghost, _) => stamp(&mut canvas, &["NN"], left + 4, head + 6),
        (_, true) => stamp(&mut canvas, &["NN", "ii"], left + 4, head + 5),
        (_, false) => stamp(&mut canvas, &["NN"], left + 4, head + 5),
    }

    match act {
        Act::Rest | Act::Sleep | Act::Listen => {
            stamp(&mut canvas, &["U", "U", "U", "F"], left, body);
            stamp(&mut canvas, &["U", "U", "U", "F"], left + 9, body);
        }
        Act::Work => {
            stamp(&mut canvas, &["GGGGGGGG", "GGGGGGGG", "GGGggGGG", "GGGGGGGG"], left + 1, 13);
            stamp(&mut canvas, &["gggggggggg"], left, 17);
            // One paw and then the other.
            stamp(&mut canvas, &["FF"], left - 1, 15 + i32::from(beat));
            stamp(&mut canvas, &["FF"], left + 9, 15 + i32::from(!beat));
        }
        Act::Wave => {
            stamp(&mut canvas, &["U", "U", "U", "F"], left, body);
            let (arm, up): (&[&str], i32) =
                if beat { (&[".FF", ".FF", "..U", "UUU"], 4) } else { (&[".FF", ".FF", "UU."], 2) };
            stamp(&mut canvas, arm, left + 10, body - up);
        }
        Act::Cheer => {
            stamp(&mut canvas, &["FF.", "FF.", ".U.", ".UU"], left - 3, body - 3);
            stamp(&mut canvas, &[".FF", ".FF", ".U.", "UU."], left + 10, body - 3);
        }
    }
    if act == Act::Listen {
        stamp(&mut canvas, &[".KKKKKKKK.", "K........K"], left, eyes_y.min(head + 1) - 2);
        stamp(&mut canvas, &["K", "K", "K"], left, head);
        stamp(&mut canvas, &["K", "K", "K"], left + 9, head);
        stamp(&mut canvas, &["KK", "KK", "KK"], left - 1, head + 2);
        stamp(&mut canvas, &["KK", "KK", "KK"], left + 9, head + 2);
    }
    if act == Act::Sleep {
        let z: &[&str] = &["ZZZZ", "..Z.", ".Z..", "ZZZZ"];
        stamp(&mut canvas, z, 12, [2, 1, 0][(tick / 3 % 3) as usize]);
    }
    canvas
}

#[cfg(test)]
mod tests {
    use super::*;

    const ACTS: [Act; 6] = [Act::Rest, Act::Work, Act::Wave, Act::Cheer, Act::Listen, Act::Sleep];

    #[test]
    fn a_project_always_gets_the_same_guest_and_neighbours_look_different() {
        let folder = |n: usize| std::path::PathBuf::from(format!("/work/project-{n}"));
        assert_eq!(Guest::choose(&folder(1), &[]), Guest::choose(&folder(1), &[]));
        let mut staying = Vec::new();
        for n in 0..64 {
            let guest = Guest::choose(&folder(n % 3), &staying);
            assert!(!staying.contains(&guest));
            staying.push(guest);
        }
        let mut kinds: Vec<_> = staying[..8].iter().map(|guest| guest.kind() as u8).collect();
        kinds.sort();
        kinds.dedup();
        assert_eq!(kinds.len(), 8, "the first eight should all be different animals");
    }

    #[test]
    fn every_pixel_has_a_colour_and_every_act_shows_a_face() {
        for seed in 0..64 {
            for act in ACTS {
                for tick in 0..36 {
                    let art = draw(Guest(seed), act, tick);
                    let bad = art.iter().flatten().find(|ch| **ch != '.' && Guest(seed).color(**ch).is_none());
                    assert_eq!(bad, None);
                    assert!(art.iter().flatten().filter(|ch| **ch == 'E').count() >= 4, "{act:?}");
                }
            }
        }
    }

    #[test]
    #[ignore = "prints the art"]
    fn print_guests() {
        for seed in 0..8 {
            for act in ACTS {
                for tick in 0..2 {
                    println!("#{seed}-{act:?}-{tick}");
                    for row in draw(Guest(seed * 9 % 64), act, tick) {
                        let color = |ch: &char| Guest(seed * 9 % 64).color(*ch).map_or("-".into(), |c| format!("{c:06x}"));
                        println!("{}", row.iter().map(color).collect::<Vec<_>>().join(" "));
                    }
                }
            }
        }
    }
}
