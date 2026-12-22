#!/usr/bin/env python3
"""Add a freshly built Waypoint.ipa to source.json (SideStore / AltStore source format).

Usage: update_source.py <ipa> <Info.plist> <downloadURL> <source.json> <raw base URL>
"""
import datetime, json, os, plistlib, sys

ipa, info_plist, download_url, source_path, raw_base = sys.argv[1:6]
info = plistlib.load(open(info_plist, "rb"))
version = info["CFBundleShortVersionString"]
build = str(info["CFBundleVersion"])
min_os = info.get("MinimumOSVersion", "18.0")
privacy = {k: v for k, v in info.items() if k.startswith("NS") and k.endswith("UsageDescription")}

if os.path.exists(source_path):
    source = json.load(open(source_path))
else:
    source = {}

source.update({
    "name": "Waypoint",
    "identifier": "com.vignesh.waypoint.source",
    "subtitle": "On-device iPhone location changer",
    "description": "Waypoint changes your iPhone's location right on the phone: teleport, walk or drive along real roads with realistic traffic, lock your spot. Needs LocalDevVPN and a one-time pairing.",
    "iconURL": f"{raw_base}/Locus/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
    "website": "https://github.com/vigneshpullannagari-wq/waypoint",
    "tintColor": "#22C3B0",
    # Older SideStore builds need these (same as SideStore's own community source).
    "sourceURL": f"{raw_base}/source.json",
    "version": 1,
    "apiVersion": "v1",
})
source.setdefault("news", [])

apps = source.setdefault("apps", [])
app = next((a for a in apps if a.get("bundleIdentifier") == info["CFBundleIdentifier"]), None)
if app is None:
    app = {"versions": []}
    apps.insert(0, app)
app.update({
    "name": "Waypoint",
    "bundleIdentifier": info["CFBundleIdentifier"],
    "developerName": "Vignesh",
    "subtitle": "Teleport, walk or drive anywhere",
    "localizedDescription": "Change your iPhone's location on the phone itself. Teleport, Walk there / Drive there along real roads with realistic traffic, lock your spot, saved places and routes. Based on Locus (MIT).",
    "iconURL": source["iconURL"],
    "tintColor": "#22C3B0",
    "category": "utilities",
    # Built unsigned, so it carries no entitlements of its own; SideStore signs it.
    "appPermissions": {"entitlements": [], "privacy": privacy},
})

entry = {
    "version": version,
    "buildVersion": build,
    "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "localizedDescription": os.environ.get("RELEASE_NOTES", f"Waypoint {version}"),
    "downloadURL": download_url,
    "size": os.path.getsize(ipa),
    "minOSVersion": min_os,
}
entry["absoluteVersion"] = f"{version}.{build}"
# Newest first; replace an existing entry for the same version + build.
app["versions"] = [entry] + [v for v in app.get("versions", [])
                             if not (v.get("version") == version and str(v.get("buildVersion")) == build)][:9]

# Older-style copies of the newest version at the app level (older SideStore reads these).
app.update({
    "appID": app["bundleIdentifier"],
    "version": entry["version"],
    "absoluteVersion": entry["absoluteVersion"],
    "versionDate": entry["date"],
    "versionDescription": entry["localizedDescription"],
    "downloadURL": entry["downloadURL"],
    "size": entry["size"],
    "screenshotURLs": app.get("screenshotURLs", []),
})

json.dump(source, open(source_path, "w"), indent=2)
print(f"source.json: Waypoint {version} ({build}) -> {download_url}")
