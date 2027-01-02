#!/usr/bin/env python3
"""Package the full privileged app for systemless installation."""

import argparse
import hashlib
from pathlib import Path
import re
import zipfile

ROOT = Path(__file__).resolve().parents[1]
APP_PATH = "system/priv-app/io.github.hg552.esimmatrix.privileged/NekokoLPA.apk"
PERMISSION_PATH = "system/etc/permissions/privapp-permissions-io.github.hg552.esimmatrix.xml"
DEFAULT_PERMISSION_PATH = (
    "system/etc/default-permissions/default-permissions-io.github.hg552.esimmatrix.xml"
)
APK_SHA256_PATH = "apk_sha256"
APK_SIZE_PATH = "apk_size"
SEPOLICY_RULE_PATH = "sepolicy.rule"
TEMPLATE_SHA256_PATH = "template_sha256"
SYSTEM_TEMPLATE_SHA256_PATH = "system/etc/esim_matrix_template_sha256"
TEMPLATE_HASH_INPUTS = (
    "customize.sh",
    "service.sh",
    SEPOLICY_RULE_PATH,
    "privapp-permissions-io.github.hg552.esimmatrix.xml",
    "default-permissions-io.github.hg552.esimmatrix.xml",
)
LF_TEXT_FILES = {
    "module.prop",
    "customize.sh",
    "service.sh",
    SEPOLICY_RULE_PATH,
    APK_SHA256_PATH,
    APK_SIZE_PATH,
    PERMISSION_PATH,
    DEFAULT_PERMISSION_PATH,
    TEMPLATE_SHA256_PATH,
    SYSTEM_TEMPLATE_SHA256_PATH,
    "META-INF/com/google/android/update-binary",
    "META-INF/com/google/android/updater-script",
}


def _read_lf(path: Path) -> bytes:
    return path.read_bytes().replace(b"\r\n", b"\n")


def compute_template_sha256(template: Path = ROOT / "magisk_template") -> str:
    """Hash static Magisk module scripts and permission XMLs.

    When this digest stays unchanged between two releases, an in-place APK
    overwrite update preserves privileged permissions without re-flashing the
    Magisk zip or rebooting the phone.
    """
    digest = hashlib.sha256()
    for name in sorted(TEMPLATE_HASH_INPUTS):
        data = _read_lf(Path(template) / name)
        digest.update(name.encode("utf-8"))
        digest.update(b"\0")
        digest.update(data)
        digest.update(b"\0")
    return digest.hexdigest()


def package(
    apk,
    output,
    version,
    template=ROOT / "magisk_template",
    update_json_url=None,
):
    match = re.fullmatch(r"(\d+\.\d+\.\d+)\+(\d+)", version)
    if match is None:
        raise ValueError("Expected an app version such as 2.4.0+600")
    if not zipfile.is_zipfile(apk):
        raise ValueError("A built APK is required")
    with zipfile.ZipFile(apk) as source:
        if "AndroidManifest.xml" not in source.namelist():
            raise ValueError("APK has no AndroidManifest.xml")
    template = Path(template)
    prop = (template / "module.prop").read_text(encoding="utf-8")
    prop = re.sub(r"^version=.*$", f"version=v{match[1]}", prop, flags=re.M)
    prop = re.sub(r"^versionCode=.*$", f"versionCode={match[2]}", prop, flags=re.M)
    if update_json_url:
        if re.search(r"^updateJson=.*$", prop, flags=re.M):
            prop = re.sub(
                r"^updateJson=.*$",
                lambda _: f"updateJson={update_json_url}",
                prop,
                flags=re.M,
            )
        else:
            prop = prop.rstrip("\r\n") + f"\nupdateJson={update_json_url}\n"
    template_sha256 = compute_template_sha256(template)
    apk_bytes = Path(apk).read_bytes()
    apk_sha256 = hashlib.sha256(apk_bytes).hexdigest()
    apk_size = len(apk_bytes)
    files = {
        "module.prop": prop.replace("\r\n", "\n").encode("utf-8"),
        "customize.sh": _read_lf(template / "customize.sh"),
        "service.sh": _read_lf(template / "service.sh"),
        SEPOLICY_RULE_PATH: _read_lf(template / SEPOLICY_RULE_PATH),
        APK_SHA256_PATH: f"{apk_sha256}\n".encode("utf-8"),
        APK_SIZE_PATH: f"{apk_size}\n".encode("utf-8"),
        TEMPLATE_SHA256_PATH: f"{template_sha256}\n".encode("utf-8"),
        SYSTEM_TEMPLATE_SHA256_PATH: f"{template_sha256}\n".encode("utf-8"),
        PERMISSION_PATH: _read_lf(template / "privapp-permissions-io.github.hg552.esimmatrix.xml"),
        DEFAULT_PERMISSION_PATH: _read_lf(
            template / "default-permissions-io.github.hg552.esimmatrix.xml"
        ),
        APP_PATH: apk_bytes,
    }
    for source in (template / "META-INF").rglob("*"):
        if source.is_file():
            rel = source.relative_to(template).as_posix()
            files[rel] = _read_lf(source) if rel in LF_TEXT_FILES else source.read_bytes()
    output = Path(output)
    output.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        for path, data in sorted(files.items()):
            entry = zipfile.ZipInfo(path)
            executable = path in ("customize.sh", "service.sh") or path.endswith("/update-binary")
            entry.external_attr = (0o100755 if executable else 0o100644) << 16
            entry.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(entry, data)
    return output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apk", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--update-json-url", default=None)
    args = parser.parse_args()
    print(
        package(
            args.apk,
            args.output,
            args.version,
            update_json_url=args.update_json_url,
        )
    )


if __name__ == "__main__":
    main()
