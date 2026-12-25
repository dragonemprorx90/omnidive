"""Adds a built runner to runner.json, its own SideStore source: runner_source.py IPA APP NOTES"""
import datetime, hashlib, json, os, pathlib, plistlib, sys

ipa, app, notes = sys.argv[1:]
info = plistlib.loads(pathlib.Path(app, "Info.plist").read_bytes())
test = plistlib.loads(pathlib.Path(app, "PlugIns/iCTRLUITests.xctest/Info.plist").read_bytes())
repo, version = "dragonemprorx90/omnidive", info["CFBundleShortVersionString"]
raw = f"https://raw.githubusercontent.com/{repo}/main"
icon = f"{raw}/vendor/iCTRL/Config/RunnerIcon/AppIcon60x60@3x.png"
path = pathlib.Path("runner.json")
before = json.loads(path.read_text())["apps"][0]
new = {
    "version": version,
    "buildVersion": info["CFBundleVersion"],
    "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "localizedDescription": notes,
    "downloadURL": f"https://github.com/{repo}/releases/download/runner-v{version}/iCTRLUITests-Runner.ipa",
    "size": os.path.getsize(ipa),
    "sha256": hashlib.sha256(pathlib.Path(ipa).read_bytes()).hexdigest(),
    "minOSVersion": test["MinimumOSVersion"],
}
path.write_text(json.dumps({
    "name": "iCTRL Runner for OmniDive",
    "identifier": f"io.github.{repo.replace('/', '.')}.runner.source",
    "sourceURL": f"{raw}/runner.json",
    "website": f"https://github.com/{repo}",
    "iconURL": icon,
    "tintColor": "FF2945",
    "apps": [{
        "name": "iCTRL Runner",
        "bundleIdentifier": info["CFBundleIdentifier"],
        "developerName": "OpenMinis, changed by Stardive and OmniDive",
        "subtitle": "Does the tapping for OmniDive and NanoDive",
        "localizedDescription": "The helper app that taps, types and reads the screen for OmniDive and NanoDive. "
        "A modified version of iCTRL by the OpenMinis authors.\n\nUse it only on your own phone.",
        "iconURL": icon,
        "tintColor": "FF2945",
        "category": "utilities",
        "versions": [new] + [v for v in before["versions"] if v["version"] != version],  # newest first
        "appPermissions": {
            "entitlements": [],
            # The older versions listed here ask for some that the new one does not.
            "privacy": before["appPermissions"]["privacy"] | {k: v for k, v in info.items() if k.endswith("UsageDescription")},
        },
    }],
    "news": [],
}, indent=2, ensure_ascii=False) + "\n")
