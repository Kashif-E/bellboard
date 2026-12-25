//! The bellhop, pixel by pixel. Every pose is built from one body so he stays the same person.

pub const WIDTH: usize = 24;
pub const HEIGHT: usize = 24;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Pose {
    /// Nothing to do: stands, breathes, blinks.
    Idle,
    /// Sessions are working: walks with a suitcase.
    Walk,
    /// A session needs the person: hops and rings.
    Ring,
    /// A session just finished: both arms up.
    Cheer,
    /// Clicked with nobody waiting: lifts his hat.
    Hello,
    /// Every session is asleep.
    Sleep,
}

/// H hat, h hat band, R hair, S skin, P cheek, E eye, M mouth, U coat, u coat in shade, B button,
/// W glove, T trousers, K shoe, C case, c case strap, L bell, l bell clapper, z sleep.
const HEAD: [&str; 10] = [
    ".....HHHHHH.....",
    "....HHHHHHHH....",
    "....hhhhhhhh....",
    "...RSSSSSSSSR...",
    "...RSSSSSSSSR...",
    "...SSESSSSESS...",
    "...SSESSSSESS...",
    "...SPSSSSSSPS...",
    "....SSSMMSSS....",
    ".....SSSSSS.....",
];

const COAT: [&str; 6] = [
    "....UUUhhUUU....",
    "....UUBUUBUU....",
    "....UUUUUUUU....",
    "....UUBUUBUU....",
    "....UUUUUUUU....",
    "....uuuuuuuu....",
];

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

pub fn draw(pose: Pose, tick: u64) -> Canvas {
    let mut canvas = [['.'; WIDTH]; HEIGHT];
    let beat = tick % 2 == 0;
    let hop = if matches!(pose, Pose::Ring | Pose::Cheer) && beat { 1 } else { 0 };
    // His body starts at column 4; feet stand on the bottom row.
    let (left, top) = (3, 4 - hop);
    let nod = match pose {
        Pose::Idle => i32::from(tick % 12 >= 6),
        Pose::Walk => i32::from(beat),
        Pose::Sleep => 1,
        _ => 0,
    };

    stamp(&mut canvas, &COAT, left, top + 10);

    let legs: &[&str] = match pose {
        Pose::Walk if beat => &["....TTT..TT.....", "...TTT...TTT....", "...KKK....KK...."],
        Pose::Walk => &["....TTTTTT......", ".....TTTT.......", ".....KKKK......."],
        _ => &["....TTT..TTT....", "....TTT..TTT....", "....KKK..KKK...."],
    };
    stamp(&mut canvas, legs, left, top + 16);

    stamp(&mut canvas, &HEAD, left, top + nod);
    let eyes = top + nod + 5;
    let closed = pose == Pose::Sleep || (pose == Pose::Idle && tick % 16 == 9);
    let smiling = matches!(pose, Pose::Cheer | Pose::Hello);
    if closed || smiling {
        stamp(&mut canvas, &["SSSSSSSSSS", "SSSSSSSSSS"], left + 3, eyes);
        let lid: &[&str] = if smiling { &[".E....E.", "E.E..E.E"] } else { &["........", "EE....EE"] };
        stamp(&mut canvas, lid, left + 4, eyes);
    }
    if matches!(pose, Pose::Ring | Pose::Cheer) {
        stamp(&mut canvas, &["MM"], left + 7, top + nod + 7);
    }

    // Arms, drawn last so gloves sit in front of the coat.
    const DOWN_LEFT: [&str; 5] = ["UU", "UU", "UU", "UU", "WW"];
    let hang = |canvas: &mut Canvas, x: i32| stamp(canvas, &DOWN_LEFT, x, top + 10);
    match pose {
        Pose::Idle | Pose::Sleep => {
            hang(&mut canvas, left + 2);
            hang(&mut canvas, left + 12);
        }
        Pose::Walk => {
            hang(&mut canvas, left + 2);
            hang(&mut canvas, left + 12);
            let lift = i32::from(beat);
            stamp(
                &mut canvas,
                &["..ccc..", "CCCCCCC", "CcCCCcC", "CcCCCcC", "CCCCCCC"],
                left + 11,
                top + 14 - lift,
            );
            stamp(&mut canvas, &["WW"], left + 13, top + 14 - lift);
        }
        Pose::Ring => {
            hang(&mut canvas, left + 2);
            stamp(&mut canvas, &["..UU", ".UU.", "UU..", "U..."], left + 12, top + 7);
            stamp(&mut canvas, &["WW"], left + 14, top + 6);
            let bell: &[&str] = if beat {
                &["..LL..", ".LLLL.", ".LLLL.", "LLLLLL", ".l...."]
            } else {
                &["..LL..", ".LLLL.", ".LLLL.", "LLLLLL", "....l."]
            };
            stamp(&mut canvas, bell, left + 14 + i32::from(beat), top + 1);
        }
        Pose::Cheer => {
            stamp(&mut canvas, &["WW..", "UU..", ".UU.", "..UU"], left, top + 7);
            stamp(&mut canvas, &["..WW", "..UU", ".UU.", "UU.."], left + 12, top + 7);
        }
        Pose::Hello => {
            hang(&mut canvas, left + 2);
            stamp(&mut canvas, &["..UU", ".UU.", "UU..", "U..."], left + 12, top + 7);
            // The hat leaves his head and the hair shows.
            for row in 0..3 {
                canvas[(top + row) as usize].fill('.');
            }
            stamp(&mut canvas, &["..RRRRRR..", ".RRRRRRRR."], left + 3, top + 1);
            stamp(&mut canvas, &[".HHHHH.", "HHHHHHH", "hhhhhhh"], left + 13, top + 2 - i32::from(beat));
            stamp(&mut canvas, &["WW"], left + 14, top + 5);
        }
    }

    if pose == Pose::Sleep {
        let small: &[&str] = &["zz", "zz"];
        let large: &[&str] = &["zzz", ".z.", "zzz"];
        match tick / 3 % 3 {
            0 => stamp(&mut canvas, small, 18, 6),
            1 => {
                stamp(&mut canvas, small, 18, 6);
                stamp(&mut canvas, large, 20, 1);
            }
            _ => stamp(&mut canvas, large, 20, 0),
        }
    }
    canvas
}

#[cfg(test)]
mod tests {
    use super::*;

    const POSES: [Pose; 6] =
        [Pose::Idle, Pose::Walk, Pose::Ring, Pose::Cheer, Pose::Hello, Pose::Sleep];

    #[test]
    fn he_never_leaves_the_canvas_or_loses_his_feet() {
        for pose in POSES {
            for tick in 0..48 {
                let canvas = draw(pose, tick);
                let shoes = canvas.iter().flatten().filter(|c| **c == 'K').count();
                assert!(shoes >= 4, "{pose:?} at {tick} has {shoes} shoe pixels");
                let feet = canvas.iter().rposition(|row| row.contains(&'K')).unwrap();
                assert!(feet >= HEIGHT - 3, "{pose:?} at {tick} floats at {feet}");
            }
        }
    }

    #[test]
    fn only_ringing_shows_a_bell() {
        for pose in POSES {
            let bell = draw(pose, 0).iter().flatten().any(|c| *c == 'L');
            assert_eq!(bell, pose == Pose::Ring);
        }
    }

    /// `cargo test print_poses -- --nocapture --ignored` prints every pose for a look at full size.
    #[test]
    #[ignore = "prints the art"]
    fn print_poses() {
        for pose in POSES {
            for tick in [0, 1, 9] {
                println!("#{pose:?}-{tick}");
                for row in draw(pose, tick) {
                    println!("{}", row.iter().collect::<String>());
                }
            }
        }
    }
}
