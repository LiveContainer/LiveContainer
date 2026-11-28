//! Crow desktop core. Pure Rust, no UI: manifest, installs, launches and save sync (docs/SYNC.md).

pub mod install;
pub mod manifest;
pub mod sync;

/// `<data_dir>/crow` (Linux `~/.local/share/crow`, Windows `%APPDATA%\crow`, macOS
/// `~/Library/Application Support/crow`).
pub fn crow_dir() -> std::path::PathBuf {
    dirs::data_dir().unwrap_or_else(std::env::temp_dir).join("crow")
}
