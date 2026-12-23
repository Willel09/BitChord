//! BitChord self-signing core (docs/self-sign/CONTRACT.md).
//!
//! - [`signer`]: Apple ID login, team, certificate, App IDs + App Group,
//!   provisioning profiles and signing (isideload + apple-codesign-quick).
//! - [`device`]: lockdown helpers (Wi-Fi debugging, house_arrest copy, pairing).
//! - [`refresh`]: the iOS self refresh over the pairing file at 10.7.0.1.
//! - [`wg`] + [`ffi`] (feature `ios`): loopback WireGuard peer and the UniFFI API.

pub mod device;
pub mod errors;
pub mod guard;
pub mod identity;
pub mod ids;
pub mod plistedit;
pub mod protocol;
pub mod refresh;
pub mod signer;
pub mod storage;
pub mod update;

#[cfg(feature = "ios")]
pub mod ffi;
#[cfg(feature = "ios")]
pub mod wg;

pub use isideload;

/// Address of the phone's own lockdownd through the WireGuard loopback.
pub const TUNNEL_HOST: &str = "10.7.0.1";

#[cfg(feature = "ios")]
uniffi::setup_scaffolding!("sideload");
