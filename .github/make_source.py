"""Write source.json (AltStore/SideStore source) for the Crow.ipa just built. Usage: make_source.py VERSION IPA"""
import json, os, sys, datetime
ver, ipa = sys.argv[1:3]
repo = os.environ["GITHUB_REPOSITORY"]
raw = f"https://raw.githubusercontent.com/{repo}/main"
icon = f"{raw}/assets/crow-icon.png"
json.dump({
    "name": "Crow", "identifier": "com.worrcc.crow.source",
    "subtitle": "Steam-style launcher built on LiveContainer",
    "description": "Crow: install, update and launch your own iOS apps.",
    "iconURL": icon, "website": f"https://github.com/{repo}", "tintColor": "1A9FFF",
    "apps": [{
        "name": "Crow", "bundleIdentifier": "com.kdt.livecontainer", "developerName": "Worrcc",
        "subtitle": "Launcher, installer and updater",
        "localizedDescription": "Steam-style launcher built on LiveContainer (AGPL-3.0 fork).",
        "iconURL": icon, "tintColor": "1A9FFF", "category": "utilities", "screenshotURLs": [],
        "versions": [{
            "version": ver,
            "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "size": os.path.getsize(ipa), "minOSVersion": "16.0",
            "downloadURL": f"https://github.com/{repo}/releases/download/latest/Crow.ipa",
            "localizedDescription": f"Build {ver}",
        }],
        "appPermissions": {"entitlements": [], "privacy": {}},
    }],
    "news": [],
}, open("source.json", "w"), indent=2)
