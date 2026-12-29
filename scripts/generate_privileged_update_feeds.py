#!/usr/bin/env python3
"""Generate Magisk updateJson and in-app privileged update feed assets.

Outputs written into --out-dir (uploaded directly onto each GitHub Release so
clients can fetch `/releases/latest/download/...` without hitting GitHub REST
API rate limits or creating extra commits on `main`):
  - magisk_update.json
  - magisk_changelog.md
  - privileged_update_feed.json
"""

import argparse
import hashlib
import json
from pathlib import Path
import re
from urllib.parse import quote

from package_rooted_android import ROOT, compute_template_sha256

SHA1_RE = re.compile(r"certificate SHA-1 digest:\s*([0-9a-fA-F]{40})")


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()


def parse_signatures_from_signer_txt(text: str) -> list[str]:
    seen: list[str] = []
    for match in SHA1_RE.finditer(text):
        sig = match.group(1).upper()
        if sig not in seen:
            seen.append(sig)
    return seen


def extract_changelog_section(changelog_text: str, version: str) -> str:
    """Return the section under `## [<version>]` from CHANGELOG.md, if any."""
    version_name = version.split("+", 1)[0]
    candidates = [f"## [{version}]", f"## [{version_name}]"]
    lines = changelog_text.splitlines()
    collecting = False
    collected: list[str] = []
    for line in lines:
        if any(line.startswith(prefix) for prefix in candidates):
            collecting = True
            continue
        if collecting and line.startswith("## ["):
            break
        if collecting:
            collected.append(line)
    return "\n".join(collected).strip()


def generate_feeds(
    *,
    apk: Path,
    magisk_zip: Path,
    version: str,
    repo: str,
    out_dir: Path,
    tag: str | None = None,
    signer_file: Path | None = None,
    signatures: list[str] | None = None,
    changelog: str = "",
    template: Path = ROOT / "magisk_template",
) -> dict[str, Path]:
    match = re.fullmatch(r"(\d+\.\d+\.\d+)\+(\d+)", version)
    if match is None:
        raise ValueError(f"Expected version '<semver>+<build>', got {version!r}")
    semver, build_str = match.group(1), match.group(2)
    build = int(build_str)
    tag_name = tag or f"v{version}"
    encoded_tag = quote(tag_name, safe="")

    resolved_sigs = [s.strip().upper() for s in (signatures or []) if s.strip()]
    if not resolved_sigs and signer_file is not None and signer_file.is_file():
        resolved_sigs = parse_signatures_from_signer_txt(
            signer_file.read_text(encoding="utf-8", errors="replace")
        )
    if not resolved_sigs:
        raise ValueError(
            "At least one APK SHA-1 certificate signature is required "
            "(pass --signer-file or --signature)"
        )
    for sig in resolved_sigs:
        if not re.fullmatch(r"[0-9A-F]{40}", sig):
            raise ValueError(f"Invalid SHA-1 signature: {sig!r}")

    apk_path = Path(apk)
    zip_path = Path(magisk_zip)
    if not apk_path.is_file():
        raise FileNotFoundError(f"APK not found: {apk_path}")
    if not zip_path.is_file():
        raise FileNotFoundError(f"Magisk zip not found: {zip_path}")

    apk_sha256 = sha256_file(apk_path)
    apk_size = apk_path.stat().st_size
    zip_sha256 = sha256_file(zip_path)
    zip_size = zip_path.stat().st_size
    template_sha256 = compute_template_sha256(template)

    release_base = f"https://github.com/{repo}/releases"
    release_url = f"{release_base}/tag/{encoded_tag}"
    apk_url = f"{release_base}/download/{encoded_tag}/{apk_path.name}"
    zip_url = f"{release_base}/download/{encoded_tag}/{zip_path.name}"
    changelog_url = f"{release_base}/download/{encoded_tag}/magisk_changelog.md"

    clean_changelog = changelog.strip() or f"eSIM-Matrix Rooted v{version}"
    magisk_changelog_md = f"# eSIM-Matrix Rooted v{version}\n\n{clean_changelog}\n"

    magisk_update = {
        "version": f"v{semver}",
        "versionCode": build,
        "zipUrl": zip_url,
        "changelog": changelog_url,
    }

    privileged_feed = {
        "android": {
            "community-rooted": [
                {
                    "version": semver,
                    "build": build,
                    "url": release_url,
                    "download_url": apk_url,
                    "magisk_zip_url": zip_url,
                    "apk_sha256": apk_sha256,
                    "apk_size": apk_size,
                    "magisk_zip_sha256": zip_sha256,
                    "magisk_zip_size": zip_size,
                    "magisk_template_sha256": template_sha256,
                    "changelog": clean_changelog,
                    "signatures": resolved_sigs,
                }
            ]
        }
    }

    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    changelog_out = out / "magisk_changelog.md"
    magisk_out = out / "magisk_update.json"
    feed_out = out / "privileged_update_feed.json"

    changelog_out.write_text(magisk_changelog_md, encoding="utf-8", newline="\n")
    magisk_out.write_text(
        json.dumps(magisk_update, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
        newline="\n",
    )
    feed_out.write_text(
        json.dumps(privileged_feed, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
        newline="\n",
    )
    return {
        "magisk_changelog": changelog_out,
        "magisk_update": magisk_out,
        "privileged_update_feed": feed_out,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apk", type=Path, required=True)
    parser.add_argument("--magisk-zip", type=Path, required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--repo", required=True)
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--tag", default=None)
    parser.add_argument("--signer-file", type=Path, default=None)
    parser.add_argument("--signature", action="append", default=[])
    parser.add_argument("--changelog-file", type=Path, default=None)
    parser.add_argument("--changelog-md", type=Path, default=ROOT / "CHANGELOG.md")
    args = parser.parse_args()

    changelog_text = ""
    if args.changelog_file and args.changelog_file.is_file():
        changelog_text = args.changelog_file.read_text(encoding="utf-8").strip()
    elif args.changelog_md and args.changelog_md.is_file():
        changelog_text = extract_changelog_section(
            args.changelog_md.read_text(encoding="utf-8"),
            args.version,
        )

    outputs = generate_feeds(
        apk=args.apk,
        magisk_zip=args.magisk_zip,
        version=args.version,
        repo=args.repo,
        out_dir=args.out_dir,
        tag=args.tag,
        signer_file=args.signer_file,
        signatures=args.signature,
        changelog=changelog_text,
    )
    for key, path in outputs.items():
        print(f"{key}: {path}")


if __name__ == "__main__":
    main()
