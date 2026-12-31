#!/usr/bin/env python3
"""Single-source-of-truth version bumper, preflight checker, and artifact verifier.

Keeps `pubspec.yaml`, `lib/version.dart`, `CHANGELOG.md`, and built release
artifacts strictly synchronized so a release can never ship with mismatched
version/build numbers (e.g., Release v1.4.9+157 displaying b156 in-app).
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from datetime import date
import hashlib
import json
from pathlib import Path
import re
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_ARTIFACT_PREFIX = "io.github.hg552.esimmatrix.privileged"

PUBSPEC_VERSION_RE = re.compile(
    r"^(version:\s*)(\d+\.\d+\.\d+)\+(\d+)([ \t]*)$",
    re.MULTILINE,
)
DART_VERSION_RE = re.compile(
    r"^(const\s+String\s+kAppVersion\s*=\s*')([^']+)(';)$",
    re.MULTILINE,
)
DART_BUILD_RE = re.compile(
    r"^(const\s+String\s+kAppBuildNumber\s*=\s*')([^']+)(';)$",
    re.MULTILINE,
)
CHANGELOG_HEADER_RE = re.compile(r"^## \[([^\]]+)\](.*)$")
PLACEHOLDER_RE = re.compile(r"\bTODO\b|待补充|请填写变更说明", re.IGNORECASE)


@dataclass(frozen=True)
class AppVersion:
    semver: str
    build: int

    @property
    def full(self) -> str:
        return f"{self.semver}+{self.build}"

    @property
    def clean(self) -> str:
        return f"{self.semver}-{self.build}"

    @property
    def tag(self) -> str:
        return f"v{self.full}"


def _read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def _write_preserving_newlines(path: Path, text: str) -> None:
    newline = "\n"
    if path.is_file():
        raw = path.read_bytes()
        if b"\r\n" in raw:
            newline = "\r\n"
    normalized = text.replace("\r\n", "\n")
    with path.open("w", encoding="utf-8", newline=newline) as handle:
        handle.write(normalized)


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()


def parse_pubspec_version(root: Path = ROOT) -> AppVersion:
    pubspec_path = root / "pubspec.yaml"
    if not pubspec_path.is_file():
        raise ValueError(f"pubspec.yaml not found at {pubspec_path}")
    match = PUBSPEC_VERSION_RE.search(_read_text(pubspec_path))
    if match is None:
        raise ValueError(
            "pubspec.yaml must declare 'version: X.Y.Z+BUILD' with integer BUILD"
        )
    semver = match.group(2)
    build = int(match.group(3))
    if build <= 0:
        raise ValueError(f"pubspec.yaml build number must be > 0, got {build}")
    return AppVersion(semver=semver, build=build)


def parse_version_dart(root: Path = ROOT) -> tuple[str, str]:
    dart_path = root / "lib" / "version.dart"
    if not dart_path.is_file():
        raise ValueError(f"lib/version.dart not found at {dart_path}")
    text = _read_text(dart_path)
    ver_match = DART_VERSION_RE.search(text)
    build_match = DART_BUILD_RE.search(text)
    if ver_match is None or build_match is None:
        raise ValueError(
            "lib/version.dart must define kAppVersion and kAppBuildNumber string constants"
        )
    return ver_match.group(2), build_match.group(2)


def extract_top_changelog_entry(root: Path = ROOT) -> tuple[str, str]:
    """Return (header_version, body_markdown) of the topmost `## [...]` section."""
    changelog_path = root / "CHANGELOG.md"
    if not changelog_path.is_file():
        raise ValueError(f"CHANGELOG.md not found at {changelog_path}")
    lines = _read_text(changelog_path).splitlines()
    top_version: str | None = None
    body_lines: list[str] = []
    for line in lines:
        m = CHANGELOG_HEADER_RE.match(line)
        if m:
            if top_version is None:
                top_version = m.group(1).strip()
                continue
            break
        if top_version is not None:
            body_lines.append(line)
    if top_version is None:
        raise ValueError("CHANGELOG.md contains no '## [<version>]' release sections")
    return top_version, "\n".join(body_lines).strip()


def check_release_consistency(
    root: Path = ROOT,
    *,
    require_changelog: bool = True,
) -> AppVersion:
    """Validate pubspec.yaml, lib/version.dart, and CHANGELOG.md are strictly aligned."""
    errors: list[str] = []
    version = parse_pubspec_version(root)

    try:
        dart_semver, dart_build = parse_version_dart(root)
        if dart_semver != version.semver:
            errors.append(
                f"lib/version.dart kAppVersion ({dart_semver!r}) != "
                f"pubspec.yaml ({version.semver!r}). "
                "Run: python3 scripts/release_version.py bump"
            )
        if dart_build != str(version.build):
            errors.append(
                f"lib/version.dart kAppBuildNumber ({dart_build!r}) != "
                f"pubspec.yaml ({str(version.build)!r}). "
                "Run: python3 scripts/release_version.py bump"
            )
    except ValueError as exc:
        errors.append(str(exc))

    if require_changelog:
        try:
            top_ver, body = extract_top_changelog_entry(root)
            if top_ver != version.full:
                errors.append(
                    f"CHANGELOG.md top section is '## [{top_ver}]', "
                    f"expected '## [{version.full}]'"
                )
            elif not body:
                errors.append(
                    f"CHANGELOG.md section '## [{version.full}]' has empty release notes"
                )
            elif PLACEHOLDER_RE.search(body):
                errors.append(
                    f"CHANGELOG.md section '## [{version.full}]' still contains placeholder text"
                )
        except ValueError as exc:
            errors.append(str(exc))

    if errors:
        raise ValueError("\n".join(f"- {err}" for err in errors))
    return version


def resolve_next_version(
    current: AppVersion,
    target: str | None = None,
    *,
    allow_non_increasing: bool = False,
) -> AppVersion:
    if not target:
        return AppVersion(semver=current.semver, build=current.build + 1)

    full_match = re.fullmatch(r"(\d+\.\d+\.\d+)\+(\d+)", target.strip())
    if full_match:
        semver = full_match.group(1)
        build = int(full_match.group(2))
        if build <= 0:
            raise ValueError(f"Build number must be > 0, got {build}")
        if not allow_non_increasing and build <= current.build:
            raise ValueError(
                f"New build number ({build}) must be greater than current ({current.build}); "
                "pass --allow-non-increasing to override"
            )
        return AppVersion(semver=semver, build=build)

    semver_match = re.fullmatch(r"\d+\.\d+\.\d+", target.strip())
    if semver_match:
        return AppVersion(semver=target.strip(), build=current.build + 1)

    raise ValueError(
        f"Invalid target version {target!r}. Expected 'X.Y.Z' or 'X.Y.Z+BUILD'."
    )


def bump_version(
    root: Path = ROOT,
    target: str | None = None,
    *,
    allow_non_increasing: bool = False,
    scaffold_changelog: bool = False,
    today: str | None = None,
) -> tuple[AppVersion, AppVersion]:
    """Update pubspec.yaml and lib/version.dart atomically to the next version."""
    current = parse_pubspec_version(root)
    next_ver = resolve_next_version(
        current,
        target,
        allow_non_increasing=allow_non_increasing,
    )

    pubspec_path = root / "pubspec.yaml"
    pubspec_text = _read_text(pubspec_path)
    updated_pubspec, pubspec_count = PUBSPEC_VERSION_RE.subn(
        rf"\g<1>{next_ver.full}\g<4>",
        pubspec_text,
        count=1,
    )
    if pubspec_count != 1:
        raise ValueError("Failed to update version line in pubspec.yaml")

    dart_path = root / "lib" / "version.dart"
    dart_text = _read_text(dart_path)
    updated_dart, ver_count = DART_VERSION_RE.subn(
        rf"\g<1>{next_ver.semver}\g<3>",
        dart_text,
        count=1,
    )
    updated_dart, build_count = DART_BUILD_RE.subn(
        rf"\g<1>{next_ver.build}\g<3>",
        updated_dart,
        count=1,
    )
    if ver_count != 1 or build_count != 1:
        raise ValueError("Failed to update kAppVersion / kAppBuildNumber in lib/version.dart")

    _write_preserving_newlines(pubspec_path, updated_pubspec)
    _write_preserving_newlines(dart_path, updated_dart)

    if scaffold_changelog:
        changelog_path = root / "CHANGELOG.md"
        changelog_text = _read_text(changelog_path)
        header_date = today or date.today().isoformat()
        heading = f"## [{next_ver.full}] - {header_date}"
        if f"## [{next_ver.full}]" not in changelog_text:
            section = (
                f"{heading}\n\n"
                "### ✨ 变更说明\n"
                "- TODO: 补充变更说明（如改动了 magisk_template/ 请明确提示需刷模块重启）\n\n"
            )
            first_section = re.search(r"^## \[", changelog_text, flags=re.MULTILINE)
            if first_section:
                idx = first_section.start()
                new_changelog = changelog_text[:idx] + section + changelog_text[idx:]
            else:
                new_changelog = changelog_text.rstrip() + "\n\n" + section
            _write_preserving_newlines(changelog_path, new_changelog)

    return current, next_ver


def _parse_module_prop(text: str) -> dict[str, str]:
    props: dict[str, str] = {}
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        props[key.strip()] = val.strip()
    return props


def _verify_single_dist(
    dist_dir: Path,
    version: AppVersion,
    *,
    prefix: str,
    expect_cnb_primary: bool,
    label: str,
) -> list[str]:
    errors: list[str] = []
    if not dist_dir.is_dir():
        return [f"[{label}] artifact directory does not exist: {dist_dir}"]

    for stray in sorted(dist_dir.iterdir()):
        if stray.name.startswith("esim-hub"):
            errors.append(
                f"[{label}] unexpected esim-hub binary in release artifacts: {stray.name}"
            )

    apk_name = f"{prefix}-{version.clean}-arm64-v8a.apk"
    zip_name = f"{prefix}-{version.clean}-magisk.zip"
    apk_path = dist_dir / apk_name
    zip_path = dist_dir / zip_name
    magisk_json_path = dist_dir / "magisk_update.json"
    feed_json_path = dist_dir / "privileged_update_feed.json"
    changelog_md_path = dist_dir / "magisk_changelog.md"

    for required in (apk_path, zip_path, magisk_json_path, feed_json_path, changelog_md_path):
        if not required.is_file() or required.stat().st_size <= 0:
            errors.append(f"[{label}] missing or empty artifact: {required.name}")

    if errors:
        return errors

    apk_sha256 = _sha256_file(apk_path)
    apk_size = apk_path.stat().st_size
    zip_sha256 = _sha256_file(zip_path)
    zip_size = zip_path.stat().st_size

    if not zipfile.is_zipfile(apk_path):
        errors.append(f"[{label}] {apk_name} is not a valid APK zip archive")
    else:
        with zipfile.ZipFile(apk_path) as apk_zf:
            if "AndroidManifest.xml" not in apk_zf.namelist():
                errors.append(f"[{label}] {apk_name} is missing AndroidManifest.xml")

    if not zipfile.is_zipfile(zip_path):
        errors.append(f"[{label}] {zip_name} is not a valid Magisk zip archive")
    else:
        with zipfile.ZipFile(zip_path) as zf:
            names = set(zf.namelist())
            if "module.prop" not in names:
                errors.append(f"[{label}] {zip_name} missing module.prop")
            else:
                props = _parse_module_prop(zf.read("module.prop").decode("utf-8"))
                if props.get("version") != f"v{version.semver}":
                    errors.append(
                        f"[{label}] module.prop version={props.get('version')!r}, "
                        f"expected 'v{version.semver}'"
                    )
                if props.get("versionCode") != str(version.build):
                    errors.append(
                        f"[{label}] module.prop versionCode={props.get('versionCode')!r}, "
                        f"expected '{version.build}'"
                    )
            if "apk_sha256" in names:
                embedded_sha = zf.read("apk_sha256").decode("utf-8").strip()
                if embedded_sha != apk_sha256:
                    errors.append(
                        f"[{label}] {zip_name} apk_sha256 ({embedded_sha}) != APK ({apk_sha256})"
                    )
            if "apk_size" in names:
                embedded_size = zf.read("apk_size").decode("utf-8").strip()
                if embedded_size != str(apk_size):
                    errors.append(
                        f"[{label}] {zip_name} apk_size ({embedded_size}) != APK ({apk_size})"
                    )

    magisk_json = json.loads(_read_text(magisk_json_path))
    if magisk_json.get("version") != f"v{version.semver}":
        errors.append(
            f"[{label}] magisk_update.json version={magisk_json.get('version')!r}, "
            f"expected 'v{version.semver}'"
        )
    if magisk_json.get("versionCode") != version.build:
        errors.append(
            f"[{label}] magisk_update.json versionCode={magisk_json.get('versionCode')!r}, "
            f"expected {version.build}"
        )
    zip_url = str(magisk_json.get("zipUrl") or "")
    if not zip_url.endswith(f"/{zip_name}"):
        errors.append(
            f"[{label}] magisk_update.json zipUrl ({zip_url!r}) does not end with '/{zip_name}'"
        )
    if expect_cnb_primary and not zip_url.startswith("https://cnb.cool/"):
        errors.append(
            f"[{label}] magisk_update.json zipUrl ({zip_url!r}) must point to https://cnb.cool/"
        )

    feed_json = json.loads(_read_text(feed_json_path))
    entries = (feed_json.get("android") or {}).get("community-rooted") or []
    if not entries or not isinstance(entries[0], dict):
        errors.append(
            f"[{label}] privileged_update_feed.json missing android.community-rooted entry"
        )
    else:
        entry = entries[0]
        if entry.get("version") != version.semver:
            errors.append(
                f"[{label}] feed version={entry.get('version')!r}, expected {version.semver!r}"
            )
        if entry.get("build") != version.build:
            errors.append(
                f"[{label}] feed build={entry.get('build')!r}, expected {version.build}"
            )
        if entry.get("apk_sha256") != apk_sha256:
            errors.append(f"[{label}] feed apk_sha256 does not match {apk_name}")
        if entry.get("apk_size") != apk_size:
            errors.append(f"[{label}] feed apk_size does not match {apk_name}")
        if entry.get("magisk_zip_sha256") != zip_sha256:
            errors.append(f"[{label}] feed magisk_zip_sha256 does not match {zip_name}")
        if entry.get("magisk_zip_size") != zip_size:
            errors.append(f"[{label}] feed magisk_zip_size does not match {zip_name}")
        dl_url = str(entry.get("download_url") or "")
        if not dl_url.endswith(f"/{apk_name}"):
            errors.append(
                f"[{label}] feed download_url ({dl_url!r}) does not end with '/{apk_name}'"
            )
        if expect_cnb_primary and not dl_url.startswith("https://cnb.cool/"):
            errors.append(
                f"[{label}] feed download_url ({dl_url!r}) must point to https://cnb.cool/"
            )

    return errors


def verify_artifacts(
    *,
    root: Path = ROOT,
    dist_dir: Path,
    cnb_dist_dir: Path | None = None,
    prefix: str = DEFAULT_ARTIFACT_PREFIX,
) -> AppVersion:
    version = check_release_consistency(root, require_changelog=False)
    errors = _verify_single_dist(
        dist_dir,
        version,
        prefix=prefix,
        expect_cnb_primary=False,
        label="github",
    )
    if cnb_dist_dir is not None:
        errors.extend(
            _verify_single_dist(
                cnb_dist_dir,
                version,
                prefix=prefix,
                expect_cnb_primary=True,
                label="cnb",
            )
        )
    if errors:
        raise ValueError("\n".join(f"- {err}" for err in errors))
    return version


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT, help="Repository root directory")
    subparsers = parser.add_subparsers(dest="command", required=True)

    check_p = subparsers.add_parser(
        "check",
        help="Verify pubspec.yaml, lib/version.dart, and CHANGELOG.md match",
    )
    check_p.add_argument(
        "--skip-changelog",
        action="store_true",
        help="Only validate pubspec.yaml and lib/version.dart",
    )

    bump_p = subparsers.add_parser(
        "bump",
        help="Atomically bump pubspec.yaml and lib/version.dart",
    )
    bump_p.add_argument(
        "target",
        nargs="?",
        default=None,
        help="Optional target version ('X.Y.Z' or 'X.Y.Z+BUILD'); omit to increment build by 1",
    )
    bump_p.add_argument(
        "--allow-non-increasing",
        action="store_true",
        help="Allow setting a build number <= current build",
    )
    bump_p.add_argument(
        "--scaffold-changelog",
        action="store_true",
        help="Prepend a CHANGELOG.md section template for the new version",
    )

    subparsers.add_parser(
        "notes",
        help="Print CHANGELOG.md release notes for the current pubspec version",
    )

    verify_p = subparsers.add_parser(
        "verify-artifacts",
        help="Verify built APK, Magisk zip, and update feeds match pubspec.yaml",
    )
    verify_p.add_argument("--dist", type=Path, required=True)
    verify_p.add_argument("--cnb-dist", type=Path, default=None)
    verify_p.add_argument("--prefix", default=DEFAULT_ARTIFACT_PREFIX)

    args = parser.parse_args(argv)
    try:
        if args.command == "check":
            ver = check_release_consistency(
                args.root,
                require_changelog=not args.skip_changelog,
            )
            print(f"Release version check OK: {ver.full} (tag {ver.tag})")
            return 0

        if args.command == "bump":
            old_ver, new_ver = bump_version(
                args.root,
                args.target,
                allow_non_increasing=args.allow_non_increasing,
                scaffold_changelog=args.scaffold_changelog,
            )
            print(f"Bumped version: {old_ver.full} -> {new_ver.full}")
            if args.scaffold_changelog:
                print(
                    f"Scaffolded CHANGELOG.md header '## [{new_ver.full}]'. "
                    "Fill in release notes before running 'check'."
                )
            else:
                print(
                    f"Next step: add '## [{new_ver.full}] - {date.today().isoformat()}' "
                    "to the top of CHANGELOG.md, then run "
                    "'python3 scripts/release_version.py check'."
                )
            return 0

        if args.command == "notes":
            ver = check_release_consistency(args.root, require_changelog=True)
            _, body = extract_top_changelog_entry(args.root)
            print(body)
            return 0

        if args.command == "verify-artifacts":
            ver = verify_artifacts(
                root=args.root,
                dist_dir=args.dist,
                cnb_dist_dir=args.cnb_dist,
                prefix=args.prefix,
            )
            print(f"Release artifacts verified OK for {ver.full}")
            return 0
    except ValueError as exc:
        print(f"Release check failed:\n{exc}", file=sys.stderr)
        return 1
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
