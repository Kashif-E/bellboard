//! Which small character a session gets: always the same one for the same folder, so a session can be
//! known by its face before its name is read.

use crate::protocol::Buddy;
use std::path::Path;

/// In the old app's order, which its saved file counts in.
pub const ALL: [Buddy; 8] =
    [Buddy::Cat, Buddy::Rabbit, Buddy::Bear, Buddy::Frog, Buddy::Robot, Buddy::Ghost, Buddy::Dog, Buddy::Fox];

/// The folder decides who comes. If that one is already here, the next in line does; when all eight
/// are, whoever is here least.
pub fn choose(folder: &Path, here: &[Buddy]) -> Buddy {
    let hash = folder
        .to_string_lossy()
        .bytes()
        .fold(0xcbf2_9ce4_8422_2325_u64, |hash, byte| (hash ^ byte as u64).wrapping_mul(0x0100_0000_01b3));
    let first = (hash >> 32) as usize % 64;
    let near = (0..8).map(|step| ALL[(first + step) % 8]);
    near.min_by_key(|buddy| here.iter().filter(|other| *other == buddy).count()).unwrap_or(ALL[first % 8])
}

pub fn number(buddy: Buddy) -> u8 {
    ALL.iter().position(|other| *other == buddy).unwrap_or(0) as u8
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_folder_always_gets_the_same_one_and_neighbours_look_different() {
        let folder = |n: usize| std::path::PathBuf::from(format!("/work/project-{n}"));
        assert_eq!(choose(&folder(1), &[]), choose(&folder(1), &[]));
        let mut here = Vec::new();
        for n in 0..16 {
            here.push(choose(&folder(n % 3), &here));
        }
        for eight in here.chunks(8) {
            let mut numbers: Vec<_> = eight.iter().map(|buddy| number(*buddy)).collect();
            numbers.sort();
            assert_eq!(numbers, [0, 1, 2, 3, 4, 5, 6, 7]);
        }
    }

    #[test]
    fn the_choice_is_the_old_apps() {
        // `Guest::choose` in the old app gives the animal numbered `(hash >> 32) as u8 % 64 % 8`.
        let first = choose(Path::new("/work/tide-tables"), &[]);
        let next = choose(Path::new("/work/tide-tables"), &[first]);
        assert_eq!(number(next), (number(first) + 1) % 8);
    }
}
