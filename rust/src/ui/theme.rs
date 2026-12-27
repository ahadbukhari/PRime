//! The colours, light or dark as the Mac is set.

use crate::persist::Appearance;
use gpui_kit::component::{Theme, ThemeMode};
use gpui_kit::{App, Window, WindowAppearance};
use std::sync::atomic::{AtomicBool, Ordering};

/// Plain colours are 0xRRGGBB. The washes and hairlines are 0xRRGGBBAA.
pub struct Palette {
    pub page: u32,
    pub card: u32,
    pub text: u32,
    pub text_2: u32,
    pub text_3: u32,
    pub accent: u32,
    /// Letters on the accent.
    pub accent_ink: u32,
    /// The accent where it is used for letters on the page.
    pub accent_text: u32,
    pub green: u32,
    pub amber: u32,
    pub red: u32,
    pub blue: u32,
    pub purple: u32,
    pub raise: u32,
    pub raise_2: u32,
    pub raise_3: u32,
    pub line: u32,
    pub line_2: u32,
}

const DARK: Palette = Palette {
    page: 0x0a0a0b,
    card: 0x131315,
    text: 0xf2f2f3,
    text_2: 0x9a9aa1,
    text_3: 0x828289,
    accent: 0xe4f21a,
    accent_ink: 0x151600,
    accent_text: 0xe4f21a,
    green: 0x5fd39a,
    amber: 0xffb224,
    red: 0xff6159,
    blue: 0x78a9ff,
    purple: 0xd9a3ff,
    raise: 0xffffff08,
    raise_2: 0xffffff10,
    raise_3: 0xffffff1c,
    line: 0xffffff12,
    line_2: 0xffffff1f,
};

const LIGHT: Palette = Palette {
    page: 0xf4f4f5,
    card: 0xffffff,
    text: 0x18181b,
    text_2: 0x55555c,
    text_3: 0x71717a,
    accent: 0xe4f21a,
    accent_ink: 0x151600,
    accent_text: 0x5c6200,
    green: 0x087044,
    amber: 0x946000,
    red: 0xc22a22,
    blue: 0x135bab,
    purple: 0x8133ab,
    raise: 0x0000_0006,
    raise_2: 0x0000_000c,
    raise_3: 0x0000_001f,
    line: 0x0000_0014,
    line_2: 0x0000_0022,
};

static IS_DARK: AtomicBool = AtomicBool::new(true);

pub fn th() -> &'static Palette {
    if IS_DARK.load(Ordering::Relaxed) {
        &DARK
    } else {
        &LIGHT
    }
}

/// Takes the chosen appearance, or the Mac's, for this app's colours and for the text fields.
pub fn follow(chosen: Appearance, window: &mut Window, cx: &mut App) {
    let dark = match chosen {
        Appearance::Light => false,
        Appearance::Dark => true,
        Appearance::System => matches!(
            window.appearance(),
            WindowAppearance::Dark | WindowAppearance::VibrantDark
        ),
    };
    IS_DARK.store(dark, Ordering::Relaxed);
    let mode = if dark {
        ThemeMode::Dark
    } else {
        ThemeMode::Light
    };
    Theme::change(mode, Some(window), cx);
}
