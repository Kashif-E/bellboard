//! How sessions share the window: a tree of rows and columns, with no drawing in it.

use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Side {
    Left,
    Right,
    Above,
    Below,
}

impl Side {
    fn across(self) -> bool {
        matches!(self, Side::Left | Side::Right)
    }
    fn first(self) -> bool {
        matches!(self, Side::Left | Side::Above)
    }
}

/// Where a dragged session would land on the pane under the pointer.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Zone {
    Beside(Side),
    /// Takes the pane's place; if both are on show they trade places.
    Swap,
}

/// `u` and `v` run from 0 to 1 across and down the pane.
pub fn zone_at(u: f32, v: f32) -> Zone {
    if (0.3..=0.7).contains(&u) && (0.3..=0.7).contains(&v) {
        return Zone::Swap;
    }
    let edges = [(u, Side::Left), (1.0 - u, Side::Right), (v, Side::Above), (1.0 - v, Side::Below)];
    let nearest = edges.into_iter().min_by(|a, b| a.0.total_cmp(&b.0)).map_or(Side::Right, |edge| edge.1);
    Zone::Beside(nearest)
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Rect {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

#[derive(Clone, PartialEq, Debug, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Node {
    Pane(u64),
    /// Side by side.
    Row(Vec<(f32, Node)>),
    /// One above the other.
    Column(Vec<(f32, Node)>),
}

/// A line between two panes that can be dragged.
#[derive(Clone, PartialEq, Debug)]
pub struct Divider {
    /// The way down the tree to the row or column it belongs to.
    pub path: Vec<usize>,
    /// It sits after this part.
    pub index: usize,
    pub across: bool,
    pub line: Rect,
    /// The span of the whole row or column, which a dragged position is measured against.
    pub start: f32,
    pub length: f32,
}

const SMALLEST: f32 = 0.12;

impl Node {
    fn split(across: bool, parts: Vec<(f32, Node)>) -> Node {
        if across { Node::Row(parts) } else { Node::Column(parts) }
    }

    fn parts(&self) -> Option<(bool, &Vec<(f32, Node)>)> {
        match self {
            Node::Pane(_) => None,
            Node::Row(parts) => Some((true, parts)),
            Node::Column(parts) => Some((false, parts)),
        }
    }

    fn parts_mut(&mut self) -> Option<(bool, &mut Vec<(f32, Node)>)> {
        match self {
            Node::Pane(_) => None,
            Node::Row(parts) => Some((true, parts)),
            Node::Column(parts) => Some((false, parts)),
        }
    }

    fn collect(&self, keys: &mut Vec<u64>) {
        match self {
            Node::Pane(key) => keys.push(*key),
            Node::Row(parts) | Node::Column(parts) => parts.iter().for_each(|(_, part)| part.collect(keys)),
        }
    }

    fn insert(&mut self, target: u64, side: Side, key: u64) -> bool {
        if *self == Node::Pane(target) {
            let mut pair = vec![(0.5, Node::Pane(target)), (0.5, Node::Pane(key))];
            if side.first() {
                pair.reverse();
            }
            *self = Node::split(side.across(), pair);
            return true;
        }
        let Some((across, parts)) = self.parts_mut() else { return false };
        // Already going the right way: join the line instead of nesting inside it.
        if across == side.across()
            && let Some(at) = parts.iter().position(|(_, part)| *part == Node::Pane(target))
        {
            parts[at].0 /= 2.0;
            let part = (parts[at].0, Node::Pane(key));
            parts.insert(if side.first() { at } else { at + 1 }, part);
            return true;
        }
        parts.iter_mut().any(|(_, part)| part.insert(target, side, key))
    }

    fn without(self, key: u64) -> Option<Node> {
        let (across, parts) = match self {
            Node::Pane(own) => return (own != key).then_some(Node::Pane(own)),
            Node::Row(parts) => (true, parts),
            Node::Column(parts) => (false, parts),
        };
        let mut left: Vec<(f32, Node)> = Vec::new();
        for (share, part) in parts {
            match part.without(key) {
                // A row that has come to sit directly in a row becomes part of it.
                Some(Node::Row(inner)) if across => left.extend(inner.into_iter().map(|(s, n)| (s * share, n))),
                Some(Node::Column(inner)) if !across => {
                    left.extend(inner.into_iter().map(|(s, n)| (s * share, n)));
                }
                Some(part) => left.push((share, part)),
                None => {}
            }
        }
        if left.len() < 2 {
            return left.pop().map(|(_, part)| part);
        }
        let whole: f32 = left.iter().map(|(share, _)| share).sum();
        left.iter_mut().for_each(|(share, _)| *share /= whole);
        Some(Node::split(across, left))
    }

    fn rename(&mut self, change: &impl Fn(u64) -> u64) {
        match self {
            Node::Pane(key) => *key = change(*key),
            Node::Row(parts) | Node::Column(parts) => parts.iter_mut().for_each(|(_, part)| part.rename(change)),
        }
    }

    fn measure(&self, area: Rect, path: &mut Vec<usize>, panes: &mut Vec<(u64, Rect)>, lines: &mut Vec<Divider>) {
        let Some((across, parts)) = self.parts() else {
            if let Node::Pane(key) = self {
                panes.push((*key, area));
            }
            return;
        };
        let (start, length) = if across { (area.x, area.w) } else { (area.y, area.h) };
        let (mut done, mut from) = (0.0, start);
        for (index, (share, part)) in parts.iter().enumerate() {
            done += share;
            // Edges land on whole points, so text in every pane stays sharp.
            let to = if index + 1 == parts.len() { start + length } else { (start + length * done).round() };
            let own = if across {
                Rect { x: from, w: to - from, ..area }
            } else {
                Rect { y: from, h: to - from, ..area }
            };
            path.push(index);
            part.measure(own, path, panes, lines);
            path.pop();
            if index + 1 < parts.len() {
                let line = if across { Rect { x: to, w: 0.0, ..area } } else { Rect { y: to, h: 0.0, ..area } };
                lines.push(Divider { path: path.clone(), index, across, line, start, length });
            }
            from = to;
        }
    }
}

#[derive(Clone, PartialEq, Debug, Default, Serialize, Deserialize)]
pub struct Layout(pub Option<Node>);

impl Layout {
    /// Everything at once, in rows. Panes stay wide before they become many to a row, because
    /// Claude writes in lines.
    pub fn grid(keys: &[u64], w: f32, h: f32) -> Self {
        if keys.is_empty() {
            return Self(None);
        }
        let columns = (1..=keys.len())
            .min_by_key(|&columns| {
                let rows = keys.len().div_ceil(columns);
                let (pane_w, pane_h) = (w / columns as f32, h / rows as f32);
                // About 90 letters by 24 lines is a comfortable session.
                let short = (720.0 / pane_w).max(1.0) * (440.0 / pane_h).max(1.0);
                (short * 1000.0) as u32
            })
            .unwrap_or(1);
        let even = |nodes: Vec<Node>| {
            let share = 1.0 / nodes.len() as f32;
            nodes.into_iter().map(|node| (share, node)).collect::<Vec<_>>()
        };
        let line = |keys: &[u64]| match keys {
            [one] => Node::Pane(*one),
            many => Node::Row(even(many.iter().map(|key| Node::Pane(*key)).collect())),
        };
        let mut rows: Vec<Node> = keys.chunks(columns).map(line).collect();
        Self(Some(if rows.len() == 1 { rows.remove(0) } else { Node::Column(even(rows)) }))
    }

    pub fn keys(&self) -> Vec<u64> {
        let mut keys = Vec::new();
        if let Some(root) = &self.0 {
            root.collect(&mut keys);
        }
        keys
    }

    pub fn contains(&self, key: u64) -> bool {
        self.keys().contains(&key)
    }

    pub fn remove(&mut self, key: u64) {
        self.0 = self.0.take().and_then(|root| root.without(key));
    }

    /// Puts a session beside another, moving it there if it is already on show.
    pub fn place(&mut self, target: u64, side: Side, key: u64) {
        if target == key {
            return;
        }
        self.remove(key);
        if let Some(root) = &mut self.0
            && root.insert(target, side, key)
        {
            return;
        }
        self.0 = Some(Node::Pane(key));
    }

    /// Shows a session where another one was. If both are on show, they trade places.
    pub fn swap(&mut self, target: u64, key: u64) {
        match &mut self.0 {
            Some(root) => root.rename(&|own| {
                if own == target {
                    key
                } else if own == key {
                    target
                } else {
                    own
                }
            }),
            None => self.0 = Some(Node::Pane(key)),
        }
    }

    pub fn measure(&self, w: f32, h: f32) -> (Vec<(u64, Rect)>, Vec<Divider>) {
        let (mut panes, mut lines) = (Vec::new(), Vec::new());
        if let Some(root) = &self.0 {
            root.measure(Rect { x: 0.0, y: 0.0, w, h }, &mut Vec::new(), &mut panes, &mut lines);
        }
        (panes, lines)
    }

    fn line_mut(&mut self, path: &[usize]) -> Option<&mut Vec<(f32, Node)>> {
        let mut node = self.0.as_mut()?;
        for index in path {
            node = &mut node.parts_mut()?.1.get_mut(*index)?.1;
        }
        node.parts_mut().map(|(_, parts)| parts)
    }

    /// Moves a divider to a place along its row or column, from 0 to 1.
    pub fn drag(&mut self, path: &[usize], index: usize, to: f32) {
        let Some(parts) = self.line_mut(path).filter(|parts| index + 1 < parts.len()) else { return };
        let before: f32 = parts[..index].iter().map(|(share, _)| share).sum();
        let both = parts[index].0 + parts[index + 1].0;
        let least = SMALLEST.min(both / 2.0);
        let first = (to - before).clamp(least, both - least);
        parts[index].0 = first;
        parts[index + 1].0 = both - first;
    }

    pub fn even_out(&mut self, path: &[usize]) {
        if let Some(parts) = self.line_mut(path) {
            let share = 1.0 / parts.len() as f32;
            parts.iter_mut().for_each(|(own, _)| *own = share);
        }
    }

    /// The pane you would reach by moving that way, preferring the one most in line.
    pub fn neighbour(&self, key: u64, side: Side) -> Option<u64> {
        let (panes, _) = self.measure(1000.0, 1000.0);
        let from = panes.iter().find(|(own, _)| *own == key)?.1;
        let overlap = |a: f32, a_len: f32, b: f32, b_len: f32| (a + a_len).min(b + b_len) - a.max(b);
        panes
            .iter()
            .filter_map(|(own, to)| {
                let (gap, shared) = match side {
                    Side::Left => (from.x - (to.x + to.w), overlap(from.y, from.h, to.y, to.h)),
                    Side::Right => (to.x - (from.x + from.w), overlap(from.y, from.h, to.y, to.h)),
                    Side::Above => (from.y - (to.y + to.h), overlap(from.x, from.w, to.x, to.w)),
                    Side::Below => (to.y - (from.y + from.h), overlap(from.x, from.w, to.x, to.w)),
                };
                (gap >= -1.0 && shared > 1.0 && *own != key).then_some((*own, gap * 10.0 - shared))
            })
            .min_by(|a, b| a.1.total_cmp(&b.1))
            .map(|(own, _)| own)
    }

    /// The same arrangement under other names, for saving. A pane with no new name is dropped.
    pub fn renamed(&self, name: impl Fn(u64) -> Option<u64>) -> Self {
        let mut copy = self.clone();
        for key in self.keys() {
            if name(key).is_none() {
                copy.remove(key);
            }
        }
        if let Some(root) = &mut copy.0 {
            root.rename(&|key| name(key).unwrap_or(key));
        }
        copy
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn panes(layout: &Layout) -> Vec<(u64, [i32; 4])> {
        let (panes, _) = layout.measure(1000.0, 800.0);
        panes.iter().map(|(key, r)| (*key, [r.x as i32, r.y as i32, r.w as i32, r.h as i32])).collect()
    }

    fn three() -> Layout {
        // 1 on the left; 2 above 3 on the right.
        let mut layout = Layout(Some(Node::Pane(1)));
        layout.place(1, Side::Right, 2);
        layout.place(2, Side::Below, 3);
        layout
    }

    #[test]
    fn splitting_halves_the_pane_it_lands_on() {
        assert_eq!(
            panes(&three()),
            [(1, [0, 0, 500, 800]), (2, [500, 0, 500, 400]), (3, [500, 400, 500, 400])]
        );
    }

    #[test]
    fn a_third_in_the_same_direction_joins_the_row() {
        let mut layout = Layout(Some(Node::Pane(1)));
        layout.place(1, Side::Right, 2);
        layout.place(1, Side::Left, 3);
        assert_eq!(layout.keys(), [3, 1, 2]);
        assert!(matches!(&layout.0, Some(Node::Row(parts)) if parts.len() == 3));
    }

    #[test]
    fn taking_one_out_gives_its_room_back() {
        let mut layout = three();
        layout.remove(2);
        assert_eq!(panes(&layout), [(1, [0, 0, 500, 800]), (3, [500, 0, 500, 800])]);
        layout.remove(1);
        layout.remove(3);
        assert_eq!(layout, Layout(None));
    }

    #[test]
    fn placing_moves_a_session_and_never_shows_it_twice() {
        let mut layout = three();
        layout.place(3, Side::Below, 1);
        assert_eq!(layout.keys(), [2, 3, 1]);
        layout.place(1, Side::Left, 1);
        assert_eq!(layout.keys(), [2, 3, 1]);
        layout.swap(2, 1);
        assert_eq!(layout.keys(), [1, 3, 2]);
        layout.swap(3, 9);
        assert_eq!(layout.keys(), [1, 9, 2]);
    }

    #[test]
    fn dividers_move_only_their_two_neighbours_and_stop_short_of_closing_one() {
        let mut layout = Layout::grid(&[1, 2, 3], 3000.0, 400.0);
        layout.drag(&[], 0, 0.5);
        let widths: Vec<i32> = panes(&layout).iter().map(|pane| pane.1[2]).collect();
        assert_eq!(widths, [500, 167, 333]);
        layout.drag(&[], 0, 5.0);
        assert!(panes(&layout)[1].1[2] >= 119);
        layout.even_out(&[]);
        assert_eq!(panes(&layout)[0].1[2], 333);
        // A stale path from before a pane closed does nothing.
        layout.drag(&[4, 2], 0, 0.5);
    }

    #[test]
    fn panes_fill_the_stage_exactly() {
        for count in 1..=9 {
            let keys: Vec<u64> = (0..count).collect();
            let (panes, _) = Layout::grid(&keys, 971.0, 747.0).measure(971.0, 747.0);
            let area: f32 = panes.iter().map(|(_, r)| r.w * r.h).sum();
            assert_eq!(panes.len(), count as usize);
            assert!((area - 971.0 * 747.0).abs() < 1.0, "{count} panes cover {area}");
        }
    }

    #[test]
    fn moving_focus_goes_to_the_pane_in_line() {
        let layout = three();
        assert_eq!(layout.neighbour(3, Side::Left), Some(1));
        assert_eq!(layout.neighbour(3, Side::Above), Some(2));
        assert_eq!(layout.neighbour(1, Side::Left), None);
        assert!(layout.neighbour(1, Side::Right).is_some());
    }

    #[test]
    fn dropping_near_an_edge_splits_and_in_the_middle_swaps() {
        assert_eq!(zone_at(0.5, 0.5), Zone::Swap);
        assert_eq!(zone_at(0.05, 0.4), Zone::Beside(Side::Left));
        assert_eq!(zone_at(0.6, 0.95), Zone::Beside(Side::Below));
    }

    #[test]
    fn saving_drops_panes_that_no_longer_have_a_session() {
        let saved = three().renamed(|key| (key != 2).then_some(key + 10));
        assert_eq!(saved.keys(), [11, 13]);
        let text = serde_json::to_string(&saved).unwrap();
        assert_eq!(serde_json::from_str::<Layout>(&text).unwrap(), saved);
    }
}
