#!/usr/bin/env python3
"""Independent zip-store-v1 writer (docs/SYNC.md section 3) used to produce expected.sha256.
Run: python3 make_expected.py  (from this folder). Clients must reproduce the sha256 for ./world."""
import hashlib, os, struct, zlib

INCLUDE = ["**"]
EXCLUDE = ["session.lock", "**/*_new", "**/.DS_Store", "**/._*", "**/Thumbs.db"]

def seg_match(p, s):
    # * = any run, ? = one char; no classes
    if not p: return not s
    if p[0] == "*": return any(seg_match(p[1:], s[i:]) for i in range(len(s) + 1))
    return bool(s) and (p[0] == "?" or p[0] == s[0]) and seg_match(p[1:], s[1:])

def glob(pat, path):
    def m(ps, ss):
        if not ps: return not ss
        if ps[0] == "**": return any(m(ps[1:], ss[i:]) for i in range(len(ss) + 1))
        return bool(ss) and seg_match(ps[0], ss[0]) and m(ps[1:], ss[1:])
    return m(pat.split("/"), path.split("/"))

def synced(path):
    return any(glob(p, path) for p in INCLUDE) and not any(glob(p, path) for p in EXCLUDE)

def files(root):
    out = []
    for d, _, names in os.walk(root):
        for n in names:
            full = os.path.join(d, n)
            if os.path.islink(full) or not os.path.isfile(full): continue
            rel = os.path.relpath(full, root).replace(os.sep, "/")
            if synced(rel): out.append(rel)
    return sorted(out, key=lambda r: r.encode("utf-8"))

def zip_store(root):
    body, central = b"", b""
    entries = files(root)
    for rel in entries:
        data = open(os.path.join(root, rel), "rb").read()
        name = rel.encode("utf-8")
        crc = zlib.crc32(data) & 0xFFFFFFFF
        off = len(body)
        body += struct.pack("<IHHHHHIIIHH", 0x04034B50, 20, 0x0800, 0, 0, 0x21, crc, len(data), len(data), len(name), 0) + name + data
        central += struct.pack("<IHHHHHHIIIHHHHHII", 0x02014B50, 0x0314, 20, 0x0800, 0, 0, 0x21, crc, len(data), len(data),
                               len(name), 0, 0, 0, 0, 0, off) + name
    eocd = struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, len(entries), len(entries), len(central), len(body), 0)
    return body + central + eocd, entries

if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    z, entries = zip_store(os.path.join(here, "world"))
    print("\n".join(entries))
    open(os.path.join(here, "expected.sha256"), "w").write("%s %d %d\n" % (hashlib.sha256(z).hexdigest(), len(z), len(entries)))
    open(os.path.join(here, "expected.zip"), "wb").write(z)
