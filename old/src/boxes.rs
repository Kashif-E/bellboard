//! Lines and blocks drawn as shapes instead of glyphs, so frames join up with no gaps between rows.

/// Which sides of the cell a line reaches from its centre: up, right, down, left. 1 is light, 2 heavy.
pub fn arms(ch: char) -> Option<[u8; 4]> {
    Some(match ch {
        '─' => [0, 1, 0, 1],
        '━' => [0, 2, 0, 2],
        '│' => [1, 0, 1, 0],
        '┃' => [2, 0, 2, 0],
        '┌' => [0, 1, 1, 0],
        '┐' => [0, 0, 1, 1],
        '└' => [1, 1, 0, 0],
        '┘' => [1, 0, 0, 1],
        '├' => [1, 1, 1, 0],
        '┤' => [1, 0, 1, 1],
        '┬' => [0, 1, 1, 1],
        '┴' => [1, 1, 0, 1],
        '┼' => [1, 1, 1, 1],
        '┏' => [0, 2, 2, 0],
        '┓' => [0, 0, 2, 2],
        '┗' => [2, 2, 0, 0],
        '┛' => [2, 0, 0, 2],
        '┣' => [2, 2, 2, 0],
        '┫' => [2, 0, 2, 2],
        '┳' => [0, 2, 2, 2],
        '┻' => [2, 2, 0, 2],
        '╋' => [2, 2, 2, 2],
        '╴' => [0, 0, 0, 1],
        '╵' => [1, 0, 0, 0],
        '╶' => [0, 1, 0, 0],
        '╷' => [0, 0, 1, 0],
        _ => return None,
    })
}

/// Rounded corners: does the curve go down (or up), and right (or left)?
pub fn corner(ch: char) -> Option<(bool, bool)> {
    Some(match ch {
        '╭' => (true, true),
        '╮' => (true, false),
        '╰' => (false, true),
        '╯' => (false, false),
        _ => return None,
    })
}

/// Filled parts of the cell as fractions: left, top, right, bottom; and how solid the fill is.
pub fn blocks(ch: char) -> Option<(Vec<[f32; 4]>, f32)> {
    const UPPER_LEFT: [f32; 4] = [0.0, 0.0, 0.5, 0.5];
    const UPPER_RIGHT: [f32; 4] = [0.5, 0.0, 1.0, 0.5];
    const LOWER_LEFT: [f32; 4] = [0.0, 0.5, 0.5, 1.0];
    const LOWER_RIGHT: [f32; 4] = [0.5, 0.5, 1.0, 1.0];
    const UPPER: [f32; 4] = [0.0, 0.0, 1.0, 0.5];
    const LOWER: [f32; 4] = [0.0, 0.5, 1.0, 1.0];
    let parts = match ch {
        '▀' => vec![UPPER],
        '▁'..='█' => {
            let eighths = (ch as u32 - '▁' as u32 + 1) as f32;
            vec![[0.0, 1.0 - eighths / 8.0, 1.0, 1.0]]
        }
        '▉'..='▏' => {
            let eighths = 7.0 - (ch as u32 - '▉' as u32) as f32;
            vec![[0.0, 0.0, eighths / 8.0, 1.0]]
        }
        '▐' => vec![[0.5, 0.0, 1.0, 1.0]],
        '░' => return Some((vec![[0.0, 0.0, 1.0, 1.0]], 0.25)),
        '▒' => return Some((vec![[0.0, 0.0, 1.0, 1.0]], 0.5)),
        '▓' => return Some((vec![[0.0, 0.0, 1.0, 1.0]], 0.75)),
        '▔' => vec![[0.0, 0.0, 1.0, 0.125]],
        '▕' => vec![[0.875, 0.0, 1.0, 1.0]],
        '▖' => vec![LOWER_LEFT],
        '▗' => vec![LOWER_RIGHT],
        '▘' => vec![UPPER_LEFT],
        '▙' => vec![UPPER_LEFT, LOWER],
        '▚' => vec![UPPER_LEFT, LOWER_RIGHT],
        '▛' => vec![UPPER, LOWER_LEFT],
        '▜' => vec![UPPER, LOWER_RIGHT],
        '▝' => vec![UPPER_RIGHT],
        '▞' => vec![UPPER_RIGHT, LOWER_LEFT],
        '▟' => vec![UPPER_RIGHT, LOWER],
        _ => return None,
    };
    Some((parts, 1.0))
}

pub fn is_drawn(ch: char) -> bool {
    ('\u{2500}'..='\u{259f}').contains(&ch)
        && (arms(ch).is_some() || corner(ch).is_some() || blocks(ch).is_some())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn eighth_blocks_grow_the_right_way() {
        assert_eq!(blocks('▁').unwrap().0, vec![[0.0, 0.875, 1.0, 1.0]]);
        assert_eq!(blocks('█').unwrap().0, vec![[0.0, 0.0, 1.0, 1.0]]);
        assert_eq!(blocks('▌').unwrap().0, vec![[0.0, 0.0, 0.5, 1.0]]);
        assert_eq!(blocks('▏').unwrap().0, vec![[0.0, 0.0, 0.125, 1.0]]);
    }

    #[test]
    fn every_block_element_is_drawn_and_letters_are_not() {
        for ch in '\u{2580}'..='\u{259f}' {
            assert!(is_drawn(ch), "{ch}");
        }
        assert!(is_drawn('╭') && is_drawn('─'));
        assert!(!is_drawn('a') && !is_drawn('╳'));
    }
}
