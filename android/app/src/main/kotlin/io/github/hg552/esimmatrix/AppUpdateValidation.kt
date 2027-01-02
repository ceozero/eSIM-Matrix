package io.github.hg552.esimmatrix

/**
 * Pure-JVM validation and command-building helpers for self-updates.
 *
 * Kept free of Android framework classes so unit tests run directly on the JVM
 * via `./gradlew :app:testPrivilegedDebugUnitTest`.
 */
internal object AppUpdateValidation {
    const val EXPECTED_MODULE_ID = "nekokolpa2_pvg"
    const val MODULE_APK_ENTRY =
        "system/priv-app/io.github.hg552.esimmatrix.privileged/NekokoLPA.apk"

    /** Exact hosts release downloads and redirect hops may contact. */
    val ALLOWED_HOSTS: Set<String> =
        setOf(
            "cnb.cool",
            "asset.cnb.cool",
            "assets.cnb.cool",
            "api.cnb.cool",
            "github.com",
            "objects.githubusercontent.com",
            "release-assets.githubusercontent.com",
            "raw.githubusercontent.com",
        )

    /** Lower bound to reject HTML error pages; privileged APKs are ~60 MB, zips ~33 MB. */
    const val MIN_PACKAGE_BYTES = 1_000_000L

    /** Upper bound to protect /data against runaway responses. */
    const val MAX_PACKAGE_BYTES = 300_000_000L

    /** Supported self-update execution modes. */
    val ALLOWED_UPDATE_MODES: Set<String> =
        setOf(
            "auto",
            "apk_privileged",
            "apk_root",
            "apk_system_installer",
            "magisk_module",
        )

    private val SHA256_REGEX = Regex("^[0-9a-fA-F]{64}$")
    private val SAFE_PATH_REGEX = Regex("^[A-Za-z0-9_./:-]+$")

    /** Whether [mode] is a recognized update mode. */
    fun isAllowedUpdateMode(mode: String?): Boolean =
        mode != null && ALLOWED_UPDATE_MODES.contains(mode)

    /**
     * Resolves `auto` into the best available APK install strategy:
     * 1) `apk_privileged` via `android.permission.INSTALL_PACKAGES` (no Root prompt needed)
     * 2) `apk_root` via detached `su` + `pm install -r`
     * 3) `apk_system_installer` fallback
     */
    fun selectEffectiveUpdateMode(
        requestedMode: String,
        canPrivilegedInstall: Boolean,
        hasRoot: Boolean,
    ): String =
        when (requestedMode) {
            "auto" ->
                when {
                    canPrivilegedInstall -> "apk_privileged"
                    hasRoot -> "apk_root"
                    else -> "apk_system_installer"
                }
            else -> requestedMode
        }

    /** Formats Android `PackageInstaller.STATUS_FAILURE_*` status codes cleanly. */
    fun formatPackageInstallerFailure(status: Int, statusMessage: String?): String {
        val reason =
            when (status) {
                2 -> "安装被系统策略拦截"
                3 -> "安装已中止"
                4 -> "安装包无效或损坏"
                5 -> "与已安装应用冲突（签名或版本不兼容）"
                6 -> "设备存储空间不足"
                7 -> "安装包与当前设备或系统版本不兼容"
                8 -> "系统安装器响应超时"
                else -> "系统特权安装失败（code=$status）"
            }
        val detail = statusMessage?.trim().orEmpty()
        return if (detail.isNotEmpty()) "$reason：$detail" else reason
    }

    /**
     * Whether a failed `apk_privileged` (`PackageInstaller`) status reflects an
     * OEM ROM policy/whitelist restriction (e.g. MIUI/HyperOS `PKMSImpl`
     * returning `STATUS_FAILURE_ABORTED: Permission denied` even when
     * `INSTALL_PACKAGES` is granted) that can succeed via `apk_root` or
     * `apk_system_installer`.
     */
    fun shouldFallbackFromPrivilegedInstall(
        status: Int,
        statusMessage: String?,
    ): Boolean {
        if (status == -1 || status == 2) return true
        if (status == 1 || status == 3) {
            val msg = statusMessage?.trim()?.lowercase().orEmpty()
            return msg.contains("permission denied") ||
                msg.contains("not allowed") ||
                msg.contains("security") ||
                msg.contains("restricted") ||
                msg.contains("denied")
        }
        return false
    }

    /**
     * Chooses the fallback strategy when an OEM ROM blocks `apk_privileged`:
     * 1) `apk_root` (still silent & reboot-free via detached `su` + `pm install -r`)
     * 2) `confirm_intent` (PackageInstaller's own confirmation activity)
     * 3) `apk_system_installer` (FileProvider hand-off to system installer UI)
     */
    fun selectPrivilegedFallbackMode(
        hasRoot: Boolean,
        hasConfirmIntent: Boolean,
        canRequestPackageInstalls: Boolean,
    ): String? =
        when {
            hasRoot -> "apk_root"
            hasConfirmIntent -> "confirm_intent"
            canRequestPackageInstalls -> "apk_system_installer"
            else -> null
        }

    /**
     * Whether a cached Root probe result is still fresh enough to reuse during
     * capability polling, avoiding repeated `su` forks that can stall on
     * idle/low-end devices and time out `getCapabilities()`.
     */
    fun isRootProbeCacheValid(
        cachedAtMillis: Long,
        nowMillis: Long,
        hadRoot: Boolean,
        ttlWithRootMillis: Long = 20_000L,
        ttlWithoutRootMillis: Long = 8_000L,
    ): Boolean {
        if (cachedAtMillis <= 0L || nowMillis < cachedAtMillis) return false
        val ttl = if (hadRoot) ttlWithRootMillis else ttlWithoutRootMillis
        return nowMillis - cachedAtMillis < ttl
    }

    /** Extracts the lowercase host from an HTTPS URL, rejecting userinfo spoofing. */
    private fun extractHttpsHost(url: String?): String? {
        if (url.isNullOrBlank()) return null
        if (!url.startsWith("https://")) return null
        val authority =
            url.removePrefix("https://")
                .substringBefore('/')
                .substringBefore('?')
                .substringBefore('#')
        if (authority.isEmpty() || authority.contains('@')) return null
        return authority.substringBefore(':').lowercase()
    }

    /** Whether [url] is HTTPS targeting an allowlisted CNB or GitHub release host. */
    fun isAllowedDownloadUrl(url: String?): Boolean {
        val host = extractHttpsHost(url) ?: return false
        return ALLOWED_HOSTS.contains(host) || host.endsWith(".cnb.cool")
    }

    /**
     * Builds the ordered, deduplicated list of allowlisted download URLs to try
     * (CNB primary first, GitHub fallback next).
     */
    fun sanitizeCandidateUrls(primaryUrl: String?, urls: List<String>?): List<String> {
        val out = ArrayList<String>()
        fun addIfValid(raw: String?) {
            val trimmed = raw?.trim() ?: return
            if (isAllowedDownloadUrl(trimmed) && !out.contains(trimmed)) {
                out.add(trimmed)
            }
        }
        urls?.forEach(::addIfValid)
        addIfValid(primaryUrl)
        return out
    }

    /** Human-readable mirror label for download progress and fallback messages. */
    fun describeMirrorHost(url: String?): String {
        val host = extractHttpsHost(url) ?: return "镜像"
        return when {
            host == "cnb.cool" || host.endsWith(".cnb.cool") -> "CNB"
            host == "github.com" || host.endsWith(".githubusercontent.com") -> "GitHub"
            else -> host
        }
    }

    /** Whether [bytes] is within the plausible APK / Magisk module size range. */
    fun isPlausiblePackageSize(bytes: Long): Boolean =
        bytes in MIN_PACKAGE_BYTES..MAX_PACKAGE_BYTES

    /** Normalizes a 64-char hex SHA-256 string to lowercase, or null if malformed. */
    fun normalizeSha256(hex: String?): String? {
        val trimmed = hex?.trim() ?: return null
        if (!SHA256_REGEX.matches(trimmed)) return null
        return trimmed.lowercase()
    }

    /**
     * Checks [actualHex] against an optional [expectedHex].
     *
     * When [expectedHex] is null or blank, digest verification is skipped (the
     * APK signing certificate check still enforces package authenticity). When
     * [expectedHex] is present, it must be valid SHA-256 hex and match exactly.
     */
    fun matchesExpectedSha256(actualHex: String, expectedHex: String?): Boolean {
        if (expectedHex.isNullOrBlank()) return true
        val expected = normalizeSha256(expectedHex) ?: return false
        val actual = normalizeSha256(actualHex) ?: return false
        return actual == expected
    }

    /** True iff [candidateDigests] shares at least one certificate digest with [installedDigests]. */
    fun matchesAnySigner(
        candidateDigests: Collection<String>,
        installedDigests: Collection<String>,
    ): Boolean {
        val installed =
            installedDigests.mapNotNull { it.trim().takeIf(String::isNotEmpty)?.lowercase() }.toSet()
        if (installed.isEmpty()) return false
        return candidateDigests.any {
            val normalized = it.trim().lowercase()
            normalized.isNotEmpty() && installed.contains(normalized)
        }
    }

    /** Parses a Magisk `module.prop` text into key -> value pairs. */
    fun parseModuleProp(text: String): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        for (rawLine in text.lineSequence()) {
            val line = rawLine.trim()
            if (line.isEmpty() || line.startsWith("#")) continue
            val idx = line.indexOf('=')
            if (idx <= 0) continue
            val key = line.substring(0, idx).trim()
            val value = line.substring(idx + 1).trim()
            if (key.isNotEmpty()) out[key] = value
        }
        return out
    }

    /** Validates parsed `module.prop` fields; returns an error message or null if valid. */
    fun validateModuleProp(props: Map<String, String>): String? {
        val id = props["id"]?.trim()
        if (id.isNullOrEmpty()) return "module.prop missing id"
        if (id != EXPECTED_MODULE_ID) return "unexpected module id: $id"
        val versionCode = props["versionCode"]?.toIntOrNull()
        if (versionCode == null || versionCode <= 0) return "module.prop missing valid versionCode"
        return null
    }

    fun isSafeShellToken(token: String?): Boolean =
        !token.isNullOrEmpty() && SAFE_PATH_REGEX.matches(token)

    /**
     * Picks the module install shell command for Magisk, KernelSU, or APatch.
     *
     * Returns null when no supported root manager CLI is available or any path
     * contains unsafe characters.
     */
    fun selectModuleInstallCommand(
        magiskPath: String?,
        ksudPath: String?,
        apdPath: String?,
        zipPath: String,
    ): Pair<String, String>? {
        if (!isSafeShellToken(zipPath)) return null
        if (isSafeShellToken(magiskPath)) {
            return "magisk" to "$magiskPath --install-module $zipPath"
        }
        if (isSafeShellToken(ksudPath)) {
            return "kernelsu" to "$ksudPath module install $zipPath"
        }
        if (isSafeShellToken(apdPath)) {
            return "apatch" to "$apdPath module install $zipPath"
        }
        return null
    }

    /**
     * Builds the detached root shell script used for in-place APK self-updates.
     *
     * Running `pm install` inside a detached root script avoids having the
     * installer killed mid-flight when Android stops the app's own process, and
     * streaming via `pm install -r -S <size> < <apk>` avoids SELinux file-open
     * rejections on Android 10-16 / MIUI / HyperOS.
     */
    fun buildDetachedApkInstallScript(
        stagedApkPath: String,
        scriptPath: String,
        packageName: String,
        serviceComponent: String?,
        activityComponent: String?,
        relaunchActivity: Boolean,
    ): String {
        require(isSafeShellToken(stagedApkPath)) { "unsafe apk path" }
        require(isSafeShellToken(scriptPath)) { "unsafe script path" }
        require(isSafeShellToken(packageName)) { "unsafe package name" }
        if (serviceComponent != null) {
            require(isSafeShellToken(serviceComponent)) { "unsafe service component" }
        }
        if (activityComponent != null) {
            require(isSafeShellToken(activityComponent)) { "unsafe activity component" }
        }

        val sb = StringBuilder()
        sb.appendLine("#!/system/bin/sh")
        sb.appendLine("trap '' HUP")
        sb.appendLine("sleep 1")
        sb.appendLine("APK=$stagedApkPath")
        sb.appendLine("chmod 644 \"\$APK\" >/dev/null 2>&1 || true")
        sb.appendLine("SIZE=\$(wc -c < \"\$APK\" | tr -d ' \\r\\n')")
        sb.appendLine("if [ -n \"\$SIZE\" ] && [ \"\$SIZE\" -gt 0 ] 2>/dev/null; then")
        sb.appendLine("  pm install -r -S \"\$SIZE\" < \"\$APK\" || pm install -r \"\$APK\"")
        sb.appendLine("else")
        sb.appendLine("  pm install -r \"\$APK\"")
        sb.appendLine("fi")
        sb.appendLine("RC=\$?")
        sb.appendLine("rm -f \"\$APK\" >/dev/null 2>&1 || true")
        sb.appendLine("if [ \"\$RC\" -eq 0 ]; then")
        sb.appendLine("  sleep 1")
        if (serviceComponent != null) {
            sb.appendLine(
                "  am start-foreground-service -n $serviceComponent >/dev/null 2>&1 || " +
                    "am startservice -n $serviceComponent >/dev/null 2>&1 || true",
            )
        }
        if (relaunchActivity && activityComponent != null) {
            sb.appendLine("  am start -n $activityComponent >/dev/null 2>&1 || true")
        }
        sb.appendLine("fi")
        sb.appendLine("rm -f $scriptPath >/dev/null 2>&1 || true")
        sb.appendLine("exit \$RC")
        return sb.toString()
    }
}
