//! Shared test vectors for the Swift client (docs/DESKTOP.md): the same folder must give the same
//! zip-store-v1 bytes, and the same names the same stream keys.

use crow_core::manifest::Saves;
use crow_core::sync::engine::stream_key;
use crow_core::sync::zipstore::{list_files, write_snapshot};
use serde_json::Value;
use std::path::Path;

#[test]
fn zip_store_v1_and_stream_keys() {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/vectors/zip-store-v1");
    let want: Value = serde_json::from_slice(&std::fs::read(dir.join("expected.json")).unwrap()).unwrap();
    let saves: Saves = serde_json::from_value(want["saves"].clone()).unwrap();
    let files = list_files(&dir.join("world"), &saves.include, &saves.exclude).unwrap();
    let mut out = Vec::new();
    let info = write_snapshot(&files, &mut out).unwrap();
    if std::env::var("CROW_WRITE_VECTOR").is_ok() {
        std::fs::write(dir.join("expected.zip"), &out).unwrap();
    }
    let names: Vec<&str> = files.iter().map(|f| f.rel.as_str()).collect();
    assert_eq!(serde_json::to_value(&names).unwrap(), want["files"]);
    assert_eq!(info.sha256, want["sha256"].as_str().unwrap(), "zip bytes changed");
    assert_eq!(info.size, want["size"].as_u64().unwrap());
    for (name, key) in want["streamKeys"].as_object().unwrap() {
        assert_eq!(&stream_key(&saves, name), key.as_str().unwrap(), "{name}");
    }
}
