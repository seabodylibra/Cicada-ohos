#!/usr/bin/env python3
"""Sync shared upstream resources (strings, voiceprint model, sample audio, pinyin table, icon, VERSION)
into harmonyos/ so upstream remains the single source of truth without duplicating large files in git."""

import json
import os
import re
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OHOS = ROOT / "harmonyos"
RAW = OHOS / "entry" / "src" / "main" / "resources" / "rawfile"


def sync_file(src: Path, dst: Path) -> None:
    if not src.is_file():
        print(f"WARN: missing upstream file {src}", file=sys.stderr)
        return
    dst.parent.mkdir(parents=True, exist_ok=True)
    if dst.is_file() and dst.stat().st_size == src.stat().st_size and dst.stat().st_mtime >= src.stat().st_mtime:
        return
    shutil.copy2(src, dst)
    print(f"synced {src.relative_to(ROOT)} -> {dst.relative_to(ROOT)}")


def sync_version() -> None:
    version_file = ROOT / "VERSION"
    if not version_file.is_file():
        return
    version = version_file.read_text(encoding="utf-8").strip()
    parts = [int(p) for p in re.split(r"[.\-]", version)[:3] if p.isdigit()]
    while len(parts) < 3:
        parts.append(0)
    version_code = parts[0] * 10000 + parts[1] * 100 + parts[2]

    app_json = OHOS / "AppScope" / "app.json5"
    if app_json.is_file():
        data = json.loads(app_json.read_text(encoding="utf-8"))
        if data["app"].get("versionName") != version or data["app"].get("versionCode") != version_code:
            data["app"]["versionName"] = version
            data["app"]["versionCode"] = version_code
            app_json.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
            print(f"updated AppScope/app.json5 -> {version} ({version_code})")

    for pkg_path in [OHOS / "oh-package.json5", OHOS / "entry" / "oh-package.json5"]:
        if pkg_path.is_file():
            data = json.loads(pkg_path.read_text(encoding="utf-8"))
            if data.get("version") != version:
                data["version"] = version
                pkg_path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
                print(f"updated {pkg_path.relative_to(ROOT)} -> {version}")

    # Write version rawfile for runtime display
    ver_raw = RAW / "VERSION"
    ver_raw.parent.mkdir(parents=True, exist_ok=True)
    ver_raw.write_text(version + "\n", encoding="utf-8")


def main() -> None:
    sync_version()

    # App icon: use full-bleed 512x512 site/icon.png (no macOS outer padding) for splash/in-app icon
    icon = ROOT / "site" / "icon.png"
    if not icon.is_file():
        icon = ROOT / "docs" / "icon.png"
    sync_file(icon, OHOS / "AppScope" / "resources" / "base" / "media" / "app_icon.png")
    sync_file(icon, OHOS / "entry" / "src" / "main" / "resources" / "base" / "media" / "app_icon.png")
    sync_file(icon, OHOS / "entry" / "src" / "main" / "resources" / "base" / "media" / "startIcon.png")

    # Localization strings from Mac Resources/*.lproj + Android platform strings
    for lang in ["zh-Hans", "en", "ja", "ko"]:
        src_lproj = ROOT / "Resources" / f"{lang}.lproj"
        dst_lproj = RAW / "lproj" / f"{lang}.lproj"
        for fname in ["Localizable.strings", "Localizable.stringsdict"]:
            f = src_lproj / fname
            if f.is_file():
                sync_file(f, dst_lproj / fname)
        android_str = ROOT / "android" / "app" / "src" / "main" / "strings" / f"{lang}.lproj" / "Android.strings"
        if android_str.is_file():
            sync_file(android_str, dst_lproj / "Android.strings")

    # Voiceprint model, sample clip, and offline pinyin lookup table
    sync_file(ROOT / "linux" / "models" / "voiceprint.bin", RAW / "voiceprint.bin")
    sync_file(ROOT / "android" / "app" / "src" / "main" / "assets" / "sample.wav", RAW / "sample.wav")
    sync_file(ROOT / "android" / "cli" / "src" / "main" / "resources" / "pinyin.tsv", RAW / "pinyin.tsv")
    print("Resource sync complete.")


if __name__ == "__main__":
    main()
