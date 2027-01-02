import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest
import zipfile

SCRIPTS_DIR = Path(__file__).resolve().parents[2] / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import generate_privileged_update_feeds as feeds  # noqa: E402
import package_rooted_android as packager  # noqa: E402


class PrivilegedUpdateFeedsTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name)
        self.apk = root / "io.github.hg552.esimmatrix.privileged-1.4.8-152-arm64-v8a.apk"
        self.zip_path = root / "io.github.hg552.esimmatrix.privileged-1.4.8-152-magisk.zip"
        self.out_dir = root / "dist"
        self.signer_txt = root / "signer.txt"

        with zipfile.ZipFile(self.apk, "w") as apk:
            apk.writestr("AndroidManifest.xml", b"fake-manifest-bytes")

        self.signer_txt.write_text(
            "Signer #1 certificate DN: CN=Community\n"
            "Signer #1 certificate SHA-256 digest: 0123456789abcdef\n"
            "Signer #1 certificate SHA-1 digest: c47350c7ba682b34a3e584a0d58463ea42b1ad73\n",
            encoding="utf-8",
        )

    def test_packager_embeds_update_json_and_template_sha256(self):
        custom_url = "https://github.com/example/fork/releases/latest/download/magisk_update.json"
        packager.package(
            self.apk,
            self.zip_path,
            "1.4.8+152",
            update_json_url=custom_url,
        )
        expected_hash = packager.compute_template_sha256()
        self.assertEqual(len(expected_hash), 64)

        with zipfile.ZipFile(self.zip_path) as archive:
            prop = archive.read("module.prop").decode("utf-8")
            self.assertIn("version=v1.4.8\nversionCode=152\n", prop)
            self.assertIn(f"updateJson={custom_url}", prop)
            self.assertEqual(
                archive.read(packager.APK_SHA256_PATH).decode("utf-8").strip(),
                hashlib.sha256(self.apk.read_bytes()).hexdigest(),
            )
            self.assertEqual(
                archive.read(packager.APK_SIZE_PATH).decode("utf-8").strip(),
                str(self.apk.stat().st_size),
            )
            self.assertEqual(
                archive.read(packager.TEMPLATE_SHA256_PATH).decode("utf-8").strip(),
                expected_hash,
            )
            self.assertEqual(
                archive.read(packager.SYSTEM_TEMPLATE_SHA256_PATH).decode("utf-8").strip(),
                expected_hash,
            )
            priv_xml = archive.read(packager.PERMISSION_PATH).decode("utf-8")
            self.assertIn("android.permission.INSTALL_PACKAGES", priv_xml)
            sepolicy = archive.read(packager.SEPOLICY_RULE_PATH).decode("utf-8")
            self.assertIn("priv_app_all", sepolicy)

    def test_generate_feeds_outputs_magisk_and_app_feed_json(self):
        packager.package(self.apk, self.zip_path, "1.4.8+152")
        outputs = feeds.generate_feeds(
            apk=self.apk,
            magisk_zip=self.zip_path,
            version="1.4.8+152",
            repo="ceozero/eSIM-Matrix",
            out_dir=self.out_dir,
            signer_file=self.signer_txt,
            changelog="- Added one-click update",
        )

        magisk_json = json.loads(outputs["magisk_update"].read_text(encoding="utf-8"))
        self.assertEqual(magisk_json["version"], "v1.4.8")
        self.assertEqual(magisk_json["versionCode"], 152)
        self.assertEqual(
            magisk_json["zipUrl"],
            "https://github.com/ceozero/eSIM-Matrix/releases/download/"
            "v1.4.8%2B152/io.github.hg552.esimmatrix.privileged-1.4.8-152-magisk.zip",
        )
        self.assertEqual(
            magisk_json["changelog"],
            "https://github.com/ceozero/eSIM-Matrix/releases/download/"
            "v1.4.8%2B152/magisk_changelog.md",
        )

        feed_json = json.loads(outputs["privileged_update_feed"].read_text(encoding="utf-8"))
        entries = feed_json["android"]["community-rooted"]
        self.assertEqual(len(entries), 1)
        entry = entries[0]
        self.assertEqual(entry["version"], "1.4.8")
        self.assertEqual(entry["build"], 152)
        self.assertEqual(
            entry["signatures"],
            ["C47350C7BA682B34A3E584A0D58463EA42B1AD73"],
        )
        self.assertEqual(
            entry["apk_sha256"],
            hashlib.sha256(self.apk.read_bytes()).hexdigest(),
        )
        self.assertEqual(
            entry["magisk_zip_sha256"],
            hashlib.sha256(self.zip_path.read_bytes()).hexdigest(),
        )
        self.assertEqual(
            entry["magisk_template_sha256"],
            packager.compute_template_sha256(),
        )
        self.assertIn("Added one-click update", outputs["magisk_changelog"].read_text(encoding="utf-8"))

    def test_generate_feeds_dual_mirror_cnb_primary_github_fallback(self):
        packager.package(self.apk, self.zip_path, "1.4.8+152")
        cnb_dir = Path(self.temp.name) / "dist_cnb"
        outputs = feeds.generate_feeds(
            apk=self.apk,
            magisk_zip=self.zip_path,
            version="1.4.8+152",
            repo="ceozero/eSIM-Matrix",
            out_dir=self.out_dir,
            cnb_repo="ceozero/eSIM-Matrix",
            cnb_out_dir=cnb_dir,
            signer_file=self.signer_txt,
            changelog="- CNB mirror enabled",
        )

        gh_feed = json.loads(outputs["privileged_update_feed"].read_text(encoding="utf-8"))
        gh_entry = gh_feed["android"]["community-rooted"][0]
        # Legacy <=154 clients read download_url from GitHub and require GitHub host
        self.assertTrue(gh_entry["download_url"].startswith("https://github.com/ceozero/eSIM-Matrix/"))
        # New >=155 clients read download_urls with CNB first and GitHub fallback
        self.assertEqual(len(gh_entry["download_urls"]), 2)
        self.assertTrue(gh_entry["download_urls"][0].startswith("https://cnb.cool/ceozero/eSIM-Matrix/-/releases/download/"))
        self.assertTrue(gh_entry["download_urls"][1].startswith("https://github.com/ceozero/eSIM-Matrix/releases/download/"))
        self.assertEqual(len(gh_entry["magisk_zip_urls"]), 2)
        self.assertTrue(gh_entry["magisk_zip_urls"][0].startswith("https://cnb.cool/"))

        cnb_magisk = json.loads(outputs["cnb_magisk_update"].read_text(encoding="utf-8"))
        self.assertTrue(cnb_magisk["zipUrl"].startswith("https://cnb.cool/ceozero/eSIM-Matrix/-/releases/download/"))
        self.assertTrue(cnb_magisk["changelog"].startswith("https://cnb.cool/ceozero/eSIM-Matrix/-/releases/download/"))

        cnb_feed = json.loads(outputs["cnb_privileged_update_feed"].read_text(encoding="utf-8"))
        cnb_entry = cnb_feed["android"]["community-rooted"][0]
        self.assertTrue(cnb_entry["download_url"].startswith("https://cnb.cool/"))
        self.assertEqual(cnb_entry["download_urls"], gh_entry["download_urls"])
        self.assertEqual(cnb_entry["magisk_zip_urls"], gh_entry["magisk_zip_urls"])

    def test_extract_changelog_section_matches_full_or_semver_header(self):
        sample = (
            "# Changelog\n\n"
            "## [1.4.8+152] - 2026-12-29\n"
            "- Timeout guard\n"
            "- Degraded fallback\n\n"
            "## [1.4.7+151] - 2026-12-22\n"
            "- Older release\n"
        )
        section = feeds.extract_changelog_section(sample, "1.4.8+152")
        self.assertIn("Timeout guard", section)
        self.assertNotIn("Older release", section)

    def test_rejects_missing_or_invalid_signatures(self):
        packager.package(self.apk, self.zip_path, "1.4.8+152")
        with self.assertRaises(ValueError):
            feeds.generate_feeds(
                apk=self.apk,
                magisk_zip=self.zip_path,
                version="1.4.8+152",
                repo="ceozero/eSIM-Matrix",
                out_dir=self.out_dir,
            )
        with self.assertRaises(ValueError):
            feeds.generate_feeds(
                apk=self.apk,
                magisk_zip=self.zip_path,
                version="1.4.8+152",
                repo="ceozero/eSIM-Matrix",
                out_dir=self.out_dir,
                signatures=["not-a-sha1"],
            )


if __name__ == "__main__":
    unittest.main()
