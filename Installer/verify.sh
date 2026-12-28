#!/bin/bash
# Inspect the actual distribution, not just the input paths. Does not install anything.
set -euo pipefail
cd "$(dirname "$0")/.."
product=$1
stage=$2
expanded="$stage/expanded"
pkgutil --expand-full "$product" "$expanded"
python3 - "$expanded" <<'PY'
from pathlib import Path
import sys, xml.etree.ElementTree as ET, plistlib
root = Path(sys.argv[1])
def plist(path):
    return plistlib.loads(path.read_bytes())
app = plist(Path("Info.plist"))
driver = plist(Path("Driver/Info.plist"))
rules = {
    "local.aivoiceremote.pkg.Feigu": ("/Applications", "飞咕.app", app),
    "local.aivoiceremote.pkg.FeiguMic": ("/Library/Audio/Plug-Ins/HAL", "FeiguMic.driver", driver)
}
dist = ET.parse(root / "Distribution").getroot()
assert dist.find("options").get("hostArchitectures") == "arm64"
assert dist.find("domains").get("enable_localSystem") == "true"
assert dist.find("./volume-check/allowed-os-versions/os-version").get("min")==app["LSMinimumSystemVersion"]
assert dist.find(".//must-close/app").get("id")==app["CFBundleIdentifier"]
assert {e.get("id") for e in dist.findall("./choice/pkg-ref")} == set(rules)
assert len(dist.findall("./choices-outline/line"))==2
assert all(e.get("start_selected")=="true" for e in dist.findall("choice"))
assert all((root / "Resources" / dist.find(x).get("file")).is_file() for x in ("welcome","conclusion"))
print("PASS Apple Silicon requirements, two default selections and setup instructions")
for info in root.glob("*/PackageInfo"):
    meta=ET.parse(info).getroot()
    location, name, expected=rules.pop(meta.get("identifier"))
    assert meta.get("install-location")==location, meta.attrib
    assert meta.get("relocatable")=="false" and not meta.findall(".//relocate/bundle")
    assert meta.find("scripts") is None and not (info.parent/"Scripts").exists()
    payload=info.parent/"Payload"
    assert [p.name for p in payload.iterdir() if not p.name.startswith("._")]==[name]
    assert not any(f.is_symlink() for f in payload.rglob("*"))
    details=plist(payload / name / "Contents/Info.plist")
    assert details==expected
    binary=payload / name / "Contents/MacOS" / details["CFBundleExecutable"]
    assert binary.read_bytes()==(root.parent / name / "Contents/MacOS" / details["CFBundleExecutable"]).read_bytes()
    print("PASS",location+"/"+name,details["CFBundleShortVersionString"],"fixed path, intact payload, no scripts")
assert not rules
PY
codesign --verify --deep --strict "$expanded/Feigu.pkg/Payload/飞咕.app"
codesign --verify --strict "$expanded/FeiguMic.pkg/Payload/FeiguMic.driver"
clang++ -std=c++17 Tests/SkyMic/LoadBundle.cpp -framework CoreFoundation -framework CoreAudio -o "$stage/check-factory"
"$stage/check-factory" "$expanded/FeiguMic.pkg/Payload/FeiguMic.driver"
