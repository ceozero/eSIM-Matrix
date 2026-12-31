# eSIM-Matrix 发版规则 (Release Rules)

本文件规定 **eSIM-Matrix**（含特权版 Android APK / Magisk 模块双源发版，以及关联仓库 **eSIM-Matrix-Hub**）的强制发版流程与检查门禁。所有人工操作与 AI 代理在准备发版时必须严格遵守。

---

## 1. 版本号与单一事实来源 (Single Source of Truth)

- **版本格式**：`X.Y.Z+BUILD`（例如 `1.4.9+158`）
  - `X.Y.Z`：语义化版本（对应 Android `versionName`、Magisk `version=vX.Y.Z`、App `kAppVersion`）
  - `BUILD`：正整数构建号（对应 Android `versionCode`、Magisk `versionCode`、App `kAppBuildNumber`、更新源 `build`）
  - Git / Release Tag：`vX.Y.Z+BUILD`（例如 `v1.4.9+158`）
  - 产物文件名前缀：`io.github.hg552.esimmatrix.privileged-X.Y.Z-BUILD-*`
- **构建号严格单调递增**：
  - 每次发版 `BUILD` 必须严格大于已发布的最高 `BUILD`。
  - **禁止复用已发布的 `BUILD`**。客户端更新比较逻辑为 `remoteBuild > currentBuild`；复用同号会导致已装机用户永远收不到更新，且造成 GitHub 与 CNB 的 Tag/哈希分裂。
- **严禁只改 `pubspec.yaml` 不改 `lib/version.dart`**：
  - 历史事故：`1.4.9+157` 仅改了 `pubspec.yaml` 而漏改 `lib/version.dart`（仍为 `156`），导致 Release 发的是 `157`，而手机界面、`:8787` 网关状态与 Hub 面板全部显示 `b156`。
  - **唯一推荐改版方式**：使用同步脚本一次性更新两处文件：

```bash
# 仅构建号 +1（如 1.4.9+157 -> 1.4.9+158）
python3 scripts/release_version.py bump

# 变更语义版本并构建号 +1（如 1.4.9+157 -> 1.5.0+158）
python3 scripts/release_version.py bump 1.5.0

# 同时在 CHANGELOG.md 顶部生成本次发版章节模板
python3 scripts/release_version.py bump --scaffold-changelog
```

- **运行时兜底**：`AppSettings.init()` 启动时会以 `PackageInfo.fromPlatform()` 校准 `_version` 与 `_buildNumber`，但静态常量 `lib/version.dart` 仍必须与 `pubspec.yaml` 保持 100% 一致（供诊断日志与单元测试使用）。

---

## 2. `CHANGELOG.md` 强制规则

- 每次发版必须在 `CHANGELOG.md` **最顶部**新增精确匹配的标题行：

```markdown
## [X.Y.Z+BUILD] - YYYY-MM-DD
```

- 标题下方正文不能为空，且不能残留 `TODO`、`待补充`、`请填写变更说明` 等占位符。
- GitHub Release 说明、CNB Release 说明与 `magisk_changelog.md` 均统一从此章节自动提取（由 `scripts/release_version.py notes` 与 `scripts/generate_privileged_update_feeds.py` 保证一致）。

---

## 3. 禁止覆盖已发布版本 (Release Immutability)

- 推送到 `main` 且命中 `.github/workflows/build-privileged.yml` 监听路径（`lib/**`、`assets/web/**`、`android/**`、`magisk_template/**`、`scripts/**`、`pubspec.yaml`、工作流自身）的提交会自动构建并双源发布到 GitHub 与 CNB。
- 若当前 `pubspec.yaml` 对应的 `vX.Y.Z+BUILD` Tag 或 GitHub Release 已存在于其他 commit，CI 会在构建开始前**直接失败拦截**，防止静默 `--clobber` 覆盖已发布版本。
- 如仅为文档/规则更新（如修改 `*.md`、`docs/**`），不会触发 `build-privileged.yml`，无需升版。
- 仅在排查构建或上传异常、确需重传同一版本时，允许手动通过 GitHub Actions `workflow_dispatch` 显式勾选 `allow_existing_tag = true`。

---

## 4. 产物范围与 Magisk 模板规则

- **本仓库特权版每次发版仅产出以下 5 个核心文件**（GitHub Release 与 CNB Release 各一份）：
  1. `io.github.hg552.esimmatrix.privileged-<X.Y.Z>-<BUILD>-arm64-v8a.apk`
  2. `io.github.hg552.esimmatrix.privileged-<X.Y.Z>-<BUILD>-magisk.zip`
  3. `magisk_update.json`
  4. `magisk_changelog.md`
  5. `privileged_update_feed.json`
- **禁止在本仓库 Release 中打包发布 `esim-hub-*` 二进制**：Hub 独立在 `eSIM-Matrix-Hub` 仓库构建与发版。
- **Magisk 模板变更规则**：
  - `magisk_template/` 下的 `customize.sh`、`service.sh`、`privapp-permissions-io.github.hg552.esimmatrix.xml`、`default-permissions-io.github.hg552.esimmatrix.xml` 共同参与计算 `template_sha256`。
  - 仅修改 App 代码（模板未变）时，已装机用户可走 `apk_privileged`（免 Root）或 `apk_root` 免重启静默覆盖更新。
  - 若改动了上述任意模板文件，`template_sha256` 会变化，客户端将引导刷入 Magisk 模块 zip 并重启；**必须在 `CHANGELOG.md` 中明确标注需刷入 Magisk 模块并重启一次**。
  - `customize.sh`、`service.sh` 与权限 XML 均需由 `scripts/package_rooted_android.py` 打包为 LF 换行，且必须保留 `apk_sha256` / `apk_size` 完整性校验，防止下载截断损坏导致系统清空应用数据。

---

## 5. 标准发版操作清单 (Pre-Release Checklist)

每次准备向 `main` 推送发版提交前，按顺序完成以下 5 步：

1. **升级版本号**
   ```bash
   python3 scripts/release_version.py bump --scaffold-changelog
   ```
2. **填写 `CHANGELOG.md`**
   - 替换顶部 `## [X.Y.Z+BUILD] - YYYY-MM-DD` 下的占位内容，写明真实变更；若修改了 `magisk_template/`，明确提示需要刷入 Magisk 模块并重启。
3. **运行本地预检与脚本单测**
   ```bash
   python3 scripts/release_version.py check
   python3 -m unittest discover -s test/scripts -p 'test_*.py' -v
   ```
   （如本机装有 Flutter，同时运行 `flutter test test/version_matches_pubspec_test.dart` 及受影响的 Dart/Kotlin 单元测试。）
4. **确认工作区干净后提交并推送到 `main`**
   - 确认不要将临时产物目录（如 `dist_ci*/`、`build/`）误提交进仓库。
   - Commit 标题建议附带版本号，例如：`fix(magisk,release): ... (1.4.9+158)`。
5. **发版后验证（CI 绿灯后）**
   - 检查 GitHub Release 与 CNB Release（`cnb.cool/ceozero/eSIM-Matrix`）均已生成 `vX.Y.Z+BUILD`，且 5 个产物齐全、说明与 `CHANGELOG.md` 一致。
   - 手机端更新完成后，核对以下 4 处版本号完全一致：
     - App 界面显示：`vX.Y.Z bBUILD`
     - 设置 → 关于：`X.Y.Z build BUILD`
     - `:8787` 控制台 / `eSIM-Matrix-Hub` 设备徽章：`vX.Y.Z bBUILD`
     - Magisk 管理器模块信息：`vX.Y.Z`（`versionCode=BUILD`）

---

## 6. CI 自动化门禁 (`.github/workflows/build-privileged.yml`)

为防止人工疏漏，CI 已强制开启以下 4 道自动检查：

1. **版本一致性预检**（构建前 5 秒快速失败）：`python3 scripts/release_version.py check` 校验 `pubspec.yaml`、`lib/version.dart`、`CHANGELOG.md` 三者完全一致且无占位符。
2. **已发版 Tag 防覆盖检查**：检测到 `vX.Y.Z+BUILD` Tag 或 GitHub Release 已指向其他 commit 时直接拦截退出。
3. **Flutter & Python 单元测试**：强制包含 `test/version_matches_pubspec_test.dart` 与 `test/scripts/test_*.py`（含 `test_release_version.py`、`test_package_rooted_android.py`、`test_generate_privileged_update_feeds.py`）。
4. **产物一致性核验**（上传前拦截）：`python3 scripts/release_version.py verify-artifacts --dist dist --cnb-dist dist_cnb` 逐一核对 GitHub 与 CNB 目录下的文件名、`module.prop` 版本号、APK/ZIP SHA-256 与大小、`magisk_update.json`、`privileged_update_feed.json`，并禁止出现残留的 `esim-hub-*` 文件。

---

## 7. 关联仓库 `eSIM-Matrix-Hub` 发版规范

`eSIM-Matrix-Hub` 独立于本仓库发版：

- 工作流位置：`eSIM-Matrix-Hub/.github/workflows/release.yml`
- 发版触发方式：在 `eSIM-Matrix-Hub` 仓库打并推送语义化 Tag `vX.Y.Z`（例如 `v1.6.2`），自动交叉编译五平台静态二进制、发布 GitHub Release 并构建推送 `ghcr.io` 多架构 Docker 镜像。
- 发版前需同步检查：
  1. `web/index.html` 中 `#footVersion` 的默认回退版本号与目标 Tag 一致；
  2. `go vet ./...` 与 `go test -v -race -count=1 ./...` 全部通过；
  3. 仅在确认代码已提交到 `main` 后再推送 `vX.Y.Z` Tag。
