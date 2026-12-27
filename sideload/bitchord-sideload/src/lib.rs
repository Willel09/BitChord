//! BitChord's Mac signing core, used by `bitchord-setup`.
//!
//! - [`signer`]: Apple ID login, team, certificate, App IDs + App Group,
//!   provisioning profiles and signing (isideload + apple-codesign-quick).
//! - [`device`]: lockdown helpers (Wi-Fi debugging, house_arrest copy, pairing).

pub mod device;
pub mod errors;
pub mod guard;
pub mod identity;
pub mod ids;
pub mod plistedit;
pub mod protocol;
pub mod signer;
pub mod storage;

pub use isideload;
