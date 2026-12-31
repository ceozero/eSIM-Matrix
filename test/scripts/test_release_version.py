import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))


def _load(name: str):
    spec = importlib.util.spec_from_file_location(name, ROOT / "scripts" / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


rv = _load("release_version")
packager = _load("package_rooted_android")
feeds = _load("generate_privileged_update_feeds")


def _seed_repo(
    root: Path,
    *,
    pubspec_ver: str = "1.4.9+157",
    dart_ver: str = "1.4.9",
    dart_build: str = "157",
    changelog: str | None = None,
) -> None:
    (root / "lib").mkdir(parents=True, exist_ok=True)
    (root / "pubspec.yaml").write_text(
        f"name: nlpa2\nversion: {pubspec_ver}\n",
        encoding="utf-8",
    )
    (root / "lib" / "version.dart").write_text(
        "// generated\n"
        f"const String kAppVersion = '{dart_ver}';\n"
        f"const String kAppBuildNumber = '{dart_build}';\n"
        "const String kCommitHash = 'dev-build';\n",
        encoding="utf-8",
    )
    if changelog is None:
        changelog = (
            "# Changelog\n\n"
            f"## [{pubspec_ver}] - 2026-12-31\n\n"
            "- Fixed version sync.\n\n"
            "## [1.4.9+156] - 2026-12-30\n\n"
            "- Previous release.\n"
        )
    (root / "CHANGELOG.md").write_text(changelog, encoding="utf-8")


class ReleaseVersionTest(unittest.TestCase):
    def test_check_passes_when_pubspec_dart_and_changelog_align(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _seed_repo(root)
            ver = rv.check_release_consistency(root)
            self.assertEqual(ver.full, "1.4.9+157")
            self.assertEqual(ver.clean, "1.4.9-157")
            self.assertEqual(ver.tag, "v1.4.9+157")

    def test_check_fails_when_version_dart_is_stale(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _seed_repo(root, pubspec_ver="1.4.9+157", dart_ver="1.4.9", dart_build="156")
            with self.assertRaisesRegex(ValueError, "kAppBuildNumber"):
                rv.check_release_consistency(root)

    def test_check_fails_when_changelog_top_section_mismatches_or_has_todo(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _seed_repo(
                root,
                pubspec_ver="1.4.9+158",
                dart_ver="1.4.9",
                dart_build="158",
                changelog="# Changelog\n\n## [1.4.9+157] - 2026-12-31\n- Old\n",
            )
            with self.assertRaisesRegex(ValueError, r"expected '## \[1\.4\.9\+158\]'"):
                rv.check_release_consistency(root)

            _seed_repo(
                root,
                pubspec_ver="1.4.9+158",
                dart_ver="1.4.9",
                dart_build="158",
                changelog="# Changelog\n\n## [1.4.9+158] - 2026-12-31\n- TODO: fill me\n",
            )
            with self.assertRaisesRegex(ValueError, "placeholder"):
                rv.check_release_consistency(root)

    def test_bump_increments_build_and_updates_both_files_atomically(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _seed_repo(root, pubspec_ver="1.4.9+157", dart_ver="1.4.9", dart_build="156")
            old_ver, new_ver = rv.bump_version(root)
            self.assertEqual(old_ver.full, "1.4.9+157")
            self.assertEqual(new_ver.full, "1.4.9+158")
            self.assertEqual(rv.parse_pubspec_version(root).full, "1.4.9+158")
            self.assertEqual(rv.parse_version_dart(root), ("1.4.9", "158"))

    def test_bump_accepts_new_semver_or_explicit_build_and_rejects_downgrade(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _seed_repo(root, pubspec_ver="1.4.9+157", dart_ver="1.4.9", dart_build="157")
            _, new_ver = rv.bump_version(root, "1.5.0")
            self.assertEqual(new_ver.full, "1.5.0+158")

            with self.assertRaisesRegex(ValueError, "must be greater"):
                rv.bump_version(root, "1.5.0+158")

            _, explicit = rv.bump_version(
                root,
                "1.5.1+160",
                scaffold_changelog=True,
                today="2026-12-31",
            )
            self.assertEqual(explicit.full, "1.5.1+160")
            top_ver, body = rv.extract_top_changelog_entry(root)
            self.assertEqual(top_ver, "1.5.1+160")
            self.assertIn("TODO", body)

    def test_verify_artifacts_validates_github_and_cnb_outputs_and_blocks_esim_hub(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _seed_repo(root, pubspec_ver="1.4.9+158", dart_ver="1.4.9", dart_build="158")
            dist = root / "dist"
            dist_cnb = root / "dist_cnb"
            dist.mkdir()
            dist_cnb.mkdir()

            apk_name = f"{rv.DEFAULT_ARTIFACT_PREFIX}-1.4.9-158-arm64-v8a.apk"
            zip_name = f"{rv.DEFAULT_ARTIFACT_PREFIX}-1.4.9-158-magisk.zip"
            apk_path = dist / apk_name
            with zipfile.ZipFile(apk_path, "w") as zf:
                zf.writestr("AndroidManifest.xml", b"<manifest/>")
            zip_path = dist / zip_name
            packager.package(
                apk_path,
                zip_path,
                "1.4.9+158",
                update_json_url="https://cnb.cool/ceozero/eSIM-Matrix/-/releases/latest/download/magisk_update.json",
            )
            (dist_cnb / apk_name).write_bytes(apk_path.read_bytes())
            (dist_cnb / zip_name).write_bytes(zip_path.read_bytes())

            feeds.generate_feeds(
                apk=apk_path,
                magisk_zip=zip_path,
                version="1.4.9+158",
                repo="ceozero/eSIM-Matrix",
                cnb_repo="ceozero/eSIM-Matrix",
                out_dir=dist,
                cnb_out_dir=dist_cnb,
                signatures=["A" * 40],
                changelog="Release 158 notes",
            )

            verified = rv.verify_artifacts(
                root=root,
                dist_dir=dist,
                cnb_dist_dir=dist_cnb,
            )
            self.assertEqual(verified.full, "1.4.9+158")

            # Dropping a stray esim-hub binary must fail verification.
            stray = dist / "esim-hub-1.4.9-158-linux-amd64"
            stray.write_bytes(b"binary")
            with self.assertRaisesRegex(ValueError, "esim-hub"):
                rv.verify_artifacts(root=root, dist_dir=dist, cnb_dist_dir=dist_cnb)

    def test_current_repository_passes_release_consistency(self):
        ver = rv.check_release_consistency(ROOT)
        self.assertGreater(ver.build, 0)


if __name__ == "__main__":
    unittest.main()
