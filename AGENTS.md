# eSIM-Matrix Repository Guidelines

## Release & Versioning Rules (Mandatory)

Before committing or pushing any release-impacting changes (`lib/**`, `assets/web/**`, `android/**`, `magisk_template/**`, `scripts/**`, `pubspec.yaml`, `.github/workflows/build-privileged.yml`), **always follow [RELEASE_RULES.md](RELEASE_RULES.md)**:

1. **Never edit `pubspec.yaml` version alone.** Always bump `pubspec.yaml` and `lib/version.dart` together using:
   ```bash
   python3 scripts/release_version.py bump --scaffold-changelog
   ```
2. **Never reuse an already-published build number (`versionCode`).** Every release pushed to `main` must strictly increment `+BUILD`.
3. **Update `CHANGELOG.md` top section** to `## [<semver>+<build>] - YYYY-MM-DD` with real notes (no `TODO` placeholders). If any file under `magisk_template/` changed, explicitly note that flashing the Magisk module zip and rebooting is required.
4. **Do not package `esim-hub` binaries in this repository's CI.** `eSIM-Matrix-Hub` is released independently from its own repository.
5. **Run preflight validation before finishing a release commit:**
   ```bash
   python3 scripts/release_version.py check
   python3 -m unittest discover -s test/scripts -p 'test_*.py'
   ```
