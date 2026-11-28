//! Glob rules of SYNC.md section 1: `*` and `?` stay inside one segment, `**` as a whole segment
//! matches zero or more segments, case-sensitive, a pattern without `/` matches at the root only.

/// True if `path` (relative, `/`-separated) matches `pattern`.
pub fn glob_match(pattern: &str, path: &str) -> bool {
    let p: Vec<&str> = pattern.split('/').collect();
    let s: Vec<&str> = path.split('/').collect();
    match_segs(&p, &s)
}

fn match_segs(p: &[&str], s: &[&str]) -> bool {
    match p.first() {
        None => s.is_empty(),
        Some(&"**") => (0..=s.len()).any(|i| match_segs(&p[1..], &s[i..])),
        Some(seg) => !s.is_empty() && match_seg(seg, s[0]) && match_segs(&p[1..], &s[1..]),
    }
}

/// Wildcards within one segment. Works on chars so `?` is one character, not one byte.
fn match_seg(p: &str, s: &str) -> bool {
    let (p, s): (Vec<char>, Vec<char>) = (p.chars().collect(), s.chars().collect());
    fn rec(p: &[char], s: &[char]) -> bool {
        match p.first() {
            None => s.is_empty(),
            Some('*') => (0..=s.len()).any(|i| rec(&p[1..], &s[i..])),
            Some('?') => !s.is_empty() && rec(&p[1..], &s[1..]),
            Some(c) => s.first() == Some(c) && rec(&p[1..], &s[1..]),
        }
    }
    rec(&p, &s)
}

/// A file is synced if it matches at least one include and no exclude.
pub fn selected(include: &[String], exclude: &[String], path: &str) -> bool {
    include.iter().any(|g| glob_match(g, path)) && !exclude.iter().any(|g| glob_match(g, path))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn spec_cases() {
        assert!(glob_match("session.lock", "session.lock"));
        assert!(!glob_match("session.lock", "sub/session.lock"));
        assert!(glob_match("**/*_new", "level.dat_new"));
        assert!(glob_match("**/*_new", "data/minecraft/raids.dat_new"));
        assert!(glob_match("**", "a/b/c.mca"));
        assert!(glob_match("**", "x"));
        assert!(glob_match("**/.DS_Store", ".DS_Store"));
        assert!(glob_match("**/._*", "dimensions/._r.0.0.mca"));
        assert!(!glob_match("**/._*", "dimensions/r._0.mca"));
        assert!(glob_match("progress.json", "progress.json"));
        assert!(!glob_match("Progress.json", "progress.json"), "case-sensitive");
        assert!(glob_match("r.?.?.mca", "r.1.2.mca"));
        assert!(!glob_match("r.?.mca", "r.10.mca"));
        assert!(!glob_match("*.mca", "region/r.0.0.mca"), "* never crosses /");
        assert!(glob_match("dimensions/**/r.*.mca", "dimensions/minecraft/overworld/region/r.0.0.mca"));
        assert!(glob_match("a/**/b", "a/b"));
        assert!(glob_match("é?", "éü"), "? is one character");
    }

    #[test]
    fn horizon_selection() {
        let inc = vec!["**".to_string()];
        let exc: Vec<String> = ["session.lock", "**/*_new", "**/.DS_Store", "**/._*", "**/Thumbs.db"].iter().map(|s| s.to_string()).collect();
        assert!(selected(&inc, &exc, "level.dat"));
        assert!(!selected(&inc, &exc, "session.lock"));
        assert!(selected(&inc, &exc, "players/session.lock"));
        assert!(!selected(&inc, &exc, "level.dat_new"));
        assert!(selected(&inc, &exc, "level.dat_old"));
    }
}
