"""Replace/insert only the crow-test-app entry in apps.json. Usage: make_testapp_entry.py VERSION BUILD IPA"""
import json, os, sys
version, build, ipa = sys.argv[1], int(sys.argv[2]), sys.argv[3]
entry = {
    "id": "crow-test-app",
    "name": "Crow Test App",
    "developer": "Worrcc",
    "summary": "A tiny test app for trying Crow's install, update and launch flow.",
    "description": "Exists only to test Crow end to end: install it, play it, bump the version with the CI workflow and update it. It keeps launch and tap counters in Documents/progress.json so you can check that app data survives an update.",
    "screenshots": [],
    "version": version,
    "build": build,
    "bundleID": "com.worrcc.crowtest",
    "ipa": "https://github.com/Worrcc/crow-lc/releases/download/testapp/CrowTestApp.ipa",
    "size": os.path.getsize(ipa),
    "changelog": f"Test build {version} ({build})",
    "icon": "https://raw.githubusercontent.com/Worrcc/crow-lc/main/assets/testapp-icon.png",
}
data = json.load(open("apps.json"))
apps = data["apps"]
for i, a in enumerate(apps):
    if a.get("id") == entry["id"]:
        apps[i] = {**{k: v for k, v in a.items() if k not in entry}, **entry}  # keep saves/desktop
        break
else:
    apps.append(entry)
with open("apps.json", "w") as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
    f.write("\n")
