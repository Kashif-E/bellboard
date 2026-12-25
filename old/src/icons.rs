//! Icons as inline SVG. One stroke weight and round ends throughout, to sit beside system type.

use gpui::prelude::*;
use gpui::{Hsla, Pixels, Svg, svg};

macro_rules! line_icon {
    ($name:ident, $body:literal) => {
        pub const $name: &str = concat!(
            r#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20" fill="none" stroke="black" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round">"#,
            $body,
            "</svg>"
        );
    };
}

line_icon!(PLUS, r#"<path d="M10 4v12M4 10h12"/>"#);
line_icon!(CLOSE, r#"<path d="M5.5 5.5l9 9M14.5 5.5l-9 9"/>"#);
line_icon!(WALL, r#"<rect x="3" y="3.5" width="6" height="5.5" rx="1.4"/><rect x="11" y="3.5" width="6" height="5.5" rx="1.4"/><rect x="3" y="11" width="6" height="5.5" rx="1.4"/><rect x="11" y="11" width="6" height="5.5" rx="1.4"/>"#);
line_icon!(BACK, r#"<path d="M4 8h8a4 4 0 0 1 0 8H8M7 5L4 8l3 3"/>"#);
line_icon!(SPLIT, r#"<rect x="3" y="4" width="14" height="12" rx="2"/><path d="M10 4v12"/>"#);
line_icon!(LARGER, r#"<path d="M11.5 4H16v4.5M16 4l-5 5M8.500 16H4v-4.500M4 16l5-5"/>"#);
line_icon!(SMALLER, r#"<path d="M16 9h-5V4M11 9l5-5M4 11h5v5M9 11l-5 5"/>"#);
line_icon!(MIC, r#"<rect x="7.4" y="2.800" width="5.200" height="9" rx="2.600"/><path d="M4.500 9.500a5.500 5.500 0 0 0 11 0M10 15v2.500"/>"#);
line_icon!(FOLDER, r#"<path d="M3 6.2c0-.9.7-1.7 1.6-1.7h3l1.7 1.8h6.1c.9 0 1.6.8 1.6 1.7v5.8c0 .9-.7 1.7-1.6 1.7H4.600c-.9 0-1.600-.8-1.600-1.700z"/>"#);
line_icon!(TALK, r#"<path d="M4.600 4h10.800c.9 0 1.600.7 1.600 1.600v6.300c0 .9-.7 1.600-1.600 1.600H9.200L5.700 16.300v-2.800H4.600c-.9 0-1.600-.7-1.600-1.600V5.600C3 4.700 3.700 4 4.600 4z"/>"#);
line_icon!(WINDOW, r#"<rect x="3" y="4" width="14" height="12" rx="2"/><path d="M3 7.500h14"/>"#);
line_icon!(SEARCH, r#"<circle cx="9" cy="9" r="5"/><path d="M12.800 12.800L16.500 16.500"/>"#);
line_icon!(MOON, r#"<path d="M15.500 11.800A6 6 0 0 1 8.200 4.500a6 6 0 1 0 7.300 7.300z"/>"#);
line_icon!(ARC, r#"<path d="M10 3.500a6.500 6.500 0 0 1 6.500 6.500"/>"#);
line_icon!(RING, r#"<circle cx="10" cy="10" r="6.500"/>"#);

pub const BELL: &str = r#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20" fill="black"><path d="M10 2.200c.7 0 1.200.5 1.200 1.200v.4c2.300.5 3.900 2.500 3.900 5v2.700l1.300 2.200c.3.500-.1 1.100-.7 1.100H4.300c-.6 0-1-.6-.7-1.100l1.300-2.200V8.800c0-2.500 1.600-4.500 3.900-5v-.4c0-.7.5-1.200 1.200-1.200z"/><path d="M8 16h4a2 2 0 0 1-4 0z"/></svg>"#;

/// The hung bell of the Bell board look, in layers so each can take its own colour. They share one
/// 28 by 40 frame and turn about its top edge, where the spring is fixed.
pub const SPRING: &str = r#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 28 40" fill="none" stroke="black" stroke-width="1.700" stroke-linecap="round"><path d="M14 0v2c5 0 5 3.200 0 3.200s-5 3.200 0 3.200 5 3.200 0 3.200-5 3 0 3.200v2"/></svg>"#;
pub const HUNG: &str = r#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 28 40" fill="black"><path d="M14 15.500c5 0 7 3.600 7.400 8.500.3 3.700 1.300 6 3 7.600.5.500.2 1.400-.5 1.400H4.100c-.7 0-1-.9-.5-1.400 1.700-1.600 2.700-3.900 3-7.600.4-4.900 2.400-8.500 7.400-8.500z"/></svg>"#;
pub const CLAPPER: &str = r#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 28 40" fill="black"><circle cx="14" cy="35.200" r="2.600"/></svg>"#;
pub const SHINE: &str = r#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 28 40" fill="none" stroke="black" stroke-width="1.800" stroke-linecap="round"><path d="M10.300 19.800c-1 1.800-1.200 3.800-1.400 5.800"/></svg>"#;

pub fn icon(data: &str, size: Pixels, color: Hsla) -> Svg {
    svg().data(data.as_bytes()).size(size).flex_none().text_color(color)
}
