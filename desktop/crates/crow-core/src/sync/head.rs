//! head.json (SYNC.md section 2) and the local per-stream state (section 4).

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Device {
    pub id: String,
    pub name: String,
    pub platform: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Snapshot {
    pub key: String,
    pub format: String,
    pub sha256: String,
    pub size: u64,
    pub files: u64,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Pin {
    pub revision: String,
    pub reason: String,
    pub device: String,
    pub created_at: String,
    pub size: u64,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Head {
    pub format: u32,
    pub game_id: String,
    pub stream: String,
    pub name: String,
    pub revision: String,
    pub parent: Option<String>,
    pub device: Device,
    pub created_at: String,
    pub snapshot: Snapshot,
    #[serde(default)]
    pub encryption: Value,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub game: Option<Value>,
    #[serde(default)]
    pub history: Vec<String>,
    #[serde(default)]
    pub pinned: Vec<Pin>,
    /// Fields a newer client added: carried over on push.
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

pub const SNAPSHOT_FORMAT: &str = "zip-store-v1";

impl Head {
    /// Parses and refuses heads this client cannot read ("Update Crow").
    pub fn parse(b: &[u8]) -> Result<Head, String> {
        let h: Head = serde_json::from_slice(b).map_err(|e| format!("bad head.json: {e}"))?;
        if h.format > 1 || !h.encryption.is_null() || h.snapshot.format != SNAPSHOT_FORMAT {
            return Err("This save was written by a newer Crow. Update Crow.".into());
        }
        Ok(h)
    }

    pub fn game_build(&self) -> Option<String> {
        self.game.as_ref()?.get("build")?.as_str().map(str::to_string)
    }
}

/// Local state, one JSON per `<gameId>/<streamKey>` in `<data_dir>/crow/sync/`.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct State {
    pub last_synced_revision: Option<String>,
    pub last_synced_sha256: Option<String>,
    pub fingerprint: Option<String>,
    pub folder: Option<String>,
    pub pending: Option<String>,
    /// Desktop only: the user chose "Stop syncing it" for a stream deleted here.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub ignored: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = r#"{"format":1,"gameId":"minecraft-horizon.worlds","stream":"w-3f9c2a1b7e4d0c55","name":"New World (1)",
      "revision":"6b1e","parent":null,"device":{"id":"a3c1","name":"Worc's iPhone","platform":"ios"},
      "createdAt":"2026-11-27T18:04:11Z","snapshot":{"key":"snapshots/6b1e.zip","format":"zip-store-v1","sha256":"9f86","size":61833216,"files":412},
      "encryption":null,"game":{"build":"0.2.0.95","dataVersion":4671,"mods":["jei@1.2.0"]},"history":["6b1e"],
      "pinned":[{"revision":"c2d3","reason":"conflict","device":"Linux PC","createdAt":"2026-11-27T17:50:00Z","size":60011520}],
      "futureField":{"x":1}}"#;

    #[test]
    fn roundtrip_keeps_unknown_fields() {
        let h = Head::parse(SAMPLE.as_bytes()).unwrap();
        assert_eq!(h.game_build().as_deref(), Some("0.2.0.95"));
        let v: Value = serde_json::to_value(&h).unwrap();
        assert_eq!(v["futureField"]["x"], 1);
        assert_eq!(v["parent"], Value::Null);
        assert_eq!(v["encryption"], Value::Null);
        assert_eq!(v["pinned"][0]["createdAt"], "2026-11-27T17:50:00Z");
    }

    #[test]
    fn refuses_newer() {
        for (a, b) in [("\"format\":1", "\"format\":2"), ("\"encryption\":null", "\"encryption\":{\"alg\":\"x\"}"), ("zip-store-v1", "zip-store-v2")] {
            assert!(Head::parse(SAMPLE.replacen(a, b, 1).as_bytes()).is_err(), "{b}");
        }
    }
}
