//! Downloads, verifies and installs official dictionary releases for the Windows app and the
//! Linux downloader. It uses the network, so it never runs in the key processing path.
pub mod distribution;
pub mod files;
mod resource_scope;
pub mod updates;
pub mod validation;
