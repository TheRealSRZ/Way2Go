//! Bridge crate: exposes `way2go_core` to the Flutter app through flutter_rust_bridge.

pub mod api;
#[rustfmt::skip]
mod frb_generated;
mod node;
#[cfg(windows)]
mod windows_net;
