package io.github.hg552.esimmatrix

import android.Manifest
import android.app.Activity
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import androidx.annotation.RequiresApi
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import java.util.zip.ZipFile

/**
 * Self-updater plugin supporting:
 * 1) In-place rootless/rooted APK updates (with signer + optional SHA-256 verification),
 *    preserving `/system/priv-app` status without rebooting when `magisk_template/` did
 *    not change.
 * 2) Root-assisted silent APK overwrite (`pm install -r -S` via a detached root script
 *    so the installer survives our own process restart and brings `:8787` back online).
 * 3) Root-assisted Magisk / KernelSU / APatch module installation (`magisk --install-module`,
 *    `ksud module install`, `apd module install`) when `magisk_template/` changed.
 */
class AppUpdaterPlugin :
    FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {

    private var channel: MethodChannel? = null
    private var context: Context? = null
    private var activity: Activity? = null

    private val worker = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "app-updater-worker").apply { isDaemon = true }
    }
    private val probeExecutor = Executors.newFixedThreadPool(2) { runnable ->
        Thread(runnable, "app-updater-probe").apply { isDaemon = true }
    }
    private val main = Handler(Looper.getMainLooper())
    private val busy = AtomicBoolean(false)
    private val rootProbeLock = Any()

    @Volatile
    private var cachedRootProbe: RootProbeResult? = null

    @Volatile
    private var cachedRootProbeAtMillis: Long = 0L

    private var inFlightRootProbeLatch: CountDownLatch? = null

    @Volatile
    private var state: UpdateJobState = UpdateJobState()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel =
            MethodChannel(binding.binaryMessenger, CHANNEL).also {
                it.setMethodCallHandler(this)
            }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        context = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val ctx = context ?: return result.error("NO_CONTEXT", "plugin not attached", null)
        when (call.method) {
            "getCapabilities" -> {
                probeExecutor.execute {
                    val caps = runCatching { collectCapabilities(ctx) }
                    main.post {
                        caps.fold(
                            onSuccess = { result.success(it) },
                            onFailure = {
                                result.error("CAPABILITIES_FAILED", it.message ?: "probe failed", null)
                            },
                        )
                    }
                }
            }
            "getState" -> result.success(state.toMap())
            "resetState" -> {
                if (!busy.get()) {
                    state = UpdateJobState()
                }
                result.success(state.toMap())
            }
            "openUnknownSourcesSettings" -> openUnknownSourcesSettings(ctx, result)
            "startUpdate" -> handleStartUpdate(ctx, call, result)
            "rebootDevice" -> handleRebootDevice(result)
            else -> result.notImplemented()
        }
    }

    private fun handleStartUpdate(
        ctx: Context,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val url = call.argument<String>("url")?.trim()
        val rawUrls =
            (call.argument<List<*>>("urls"))?.mapNotNull { it as? String }
        val candidateUrls = AppUpdateValidation.sanitizeCandidateUrls(url, rawUrls)
        val requestedMode = call.argument<String>("mode")?.trim()?.lowercase() ?: "auto"
        val expectedSha256 = call.argument<String>("expectedSha256")?.trim()
        val targetVersion = call.argument<String>("targetVersion")?.trim() ?: ""
        val targetBuild = (call.argument<Number>("targetBuild"))?.toInt() ?: 0
        val relaunchActivity = call.argument<Boolean>("relaunchActivity") ?: false

        if (candidateUrls.isEmpty()) {
            result.error("INVALID_URL", "Download URL is not an allowed CNB/GitHub HTTPS URL", null)
            return
        }
        if (!expectedSha256.isNullOrBlank() && AppUpdateValidation.normalizeSha256(expectedSha256) == null) {
            result.error("INVALID_SHA256", "Expected SHA-256 digest is malformed", null)
            return
        }
        if (!AppUpdateValidation.isAllowedUpdateMode(requestedMode)) {
            result.error("INVALID_MODE", "Unsupported update mode: $requestedMode", null)
            return
        }
        if (!busy.compareAndSet(false, true)) {
            result.error("UPDATE_IN_PROGRESS", "An update is already running", null)
            return
        }

        val firstMirror = AppUpdateValidation.describeMirrorHost(candidateUrls.first())
        state =
            UpdateJobState(
                phase = "downloading",
                mode = requestedMode,
                progress = 0.0,
                message = "准备从 $firstMirror 下载更新包…",
                targetVersion = targetVersion,
                targetBuild = targetBuild,
                updatedAtMillis = System.currentTimeMillis(),
            )
        result.success(state.toMap())

        worker.execute {
            try {
                runUpdateJob(
                    ctx = ctx,
                    candidateUrls = candidateUrls,
                    requestedMode = requestedMode,
                    expectedSha256 = expectedSha256,
                    targetVersion = targetVersion,
                    targetBuild = targetBuild,
                    relaunchActivity = relaunchActivity,
                )
            } catch (e: Throwable) {
                Log.e(TAG, "Self-update failed", e)
                state =
                    state.copy(
                        phase = "failed",
                        message = e.message ?: "更新失败",
                        error = e.message ?: e.javaClass.simpleName,
                        updatedAtMillis = System.currentTimeMillis(),
                    )
            } finally {
                busy.set(false)
            }
        }
    }

    private fun runUpdateJob(
        ctx: Context,
        candidateUrls: List<String>,
        requestedMode: String,
        expectedSha256: String?,
        targetVersion: String,
        targetBuild: Int,
        relaunchActivity: Boolean,
    ) {
        val privilegedInstall = canPrivilegedInstall(ctx)
        val needsRootProbe =
            requestedMode == "apk_root" ||
                requestedMode == "magisk_module" ||
                (requestedMode == "auto" && !privilegedInstall)
        val probe =
            if (needsRootProbe) {
                probeRootEnvironment(forceRefresh = true)
            } else {
                RootProbeResult(hasRoot = false)
            }
        val effectiveMode =
            AppUpdateValidation.selectEffectiveUpdateMode(
                requestedMode = requestedMode,
                canPrivilegedInstall = privilegedInstall,
                hasRoot = probe.hasRoot,
            )
        state = state.copy(mode = effectiveMode, updatedAtMillis = System.currentTimeMillis())

        if (effectiveMode == "apk_privileged" && !privilegedInstall) {
            throw IllegalStateException("未获取系统特权安装权限（INSTALL_PACKAGES），请先刷入最新 Magisk 模块并重启一次，或授予 Root 权限")
        }
        if (effectiveMode == "apk_root" && !probe.hasRoot) {
            throw IllegalStateException("未获取 Root 权限，无法静默安装 APK")
        }
        if (effectiveMode == "magisk_module") {
            if (!probe.hasRoot) {
                throw IllegalStateException("未获取 Root 权限，无法刷入 Magisk 模块")
            }
            val cmdCheck =
                AppUpdateValidation.selectModuleInstallCommand(
                    magiskPath = probe.magiskPath,
                    ksudPath = probe.ksudPath,
                    apdPath = probe.apdPath,
                    zipPath = STAGED_MODULE_ZIP,
                )
            if (cmdCheck == null) {
                throw IllegalStateException("未检测到 magisk / ksud / apd 命令行工具")
            }
        }
        if (effectiveMode == "apk_system_installer" && !canRequestPackageInstalls(ctx)) {
            throw IllegalStateException("请先在系统设置中授予「安装未知应用」权限")
        }

        val dir = File(ctx.cacheDir, "app_updates").apply { mkdirs() }
        val fileName = if (effectiveMode == "magisk_module") "module.zip" else "update.apk"
        val targetFile = File(dir, fileName)

        var lastDownloadError: Throwable? = null
        var downloadedOk = false
        for (index in candidateUrls.indices) {
            val currentUrl = candidateUrls[index]
            val sourceLabel = AppUpdateValidation.describeMirrorHost(currentUrl)
            if (targetFile.exists()) targetFile.delete()
            state =
                state.copy(
                    phase = "downloading",
                    progress = 0.0,
                    downloadedBytes = 0L,
                    totalBytes = -1L,
                    message = "正在从 $sourceLabel 下载更新包…",
                    updatedAtMillis = System.currentTimeMillis(),
                )
            try {
                val actualSha256 = downloadFile(currentUrl, targetFile, sourceLabel)
                state =
                    state.copy(
                        phase = "verifying",
                        progress = 1.0,
                        message = "正在校验完整性与签名…",
                        updatedAtMillis = System.currentTimeMillis(),
                    )
                if (!AppUpdateValidation.isPlausiblePackageSize(targetFile.length())) {
                    throw IllegalStateException("下载文件大小异常（${targetFile.length()} 字节）")
                }
                if (!AppUpdateValidation.matchesExpectedSha256(actualSha256, expectedSha256)) {
                    throw IllegalStateException("SHA-256 校验失败，文件可能已损坏")
                }
                downloadedOk = true
                break
            } catch (e: Throwable) {
                targetFile.delete()
                lastDownloadError = e
                Log.w(TAG, "Download from $sourceLabel ($currentUrl) failed: ${e.message}")
                if (index + 1 < candidateUrls.size) {
                    val nextLabel = AppUpdateValidation.describeMirrorHost(candidateUrls[index + 1])
                    state =
                        state.copy(
                            phase = "downloading",
                            progress = 0.0,
                            message = "$sourceLabel 拉取失败，正在自动回退至 $nextLabel 重试…",
                            updatedAtMillis = System.currentTimeMillis(),
                        )
                }
            }
        }
        if (!downloadedOk) {
            throw lastDownloadError ?: IllegalStateException("所有更新源均下载失败")
        }

        val installedSigners = installedSignerSha256s(ctx)
        if (installedSigners.isEmpty()) {
            targetFile.delete()
            throw IllegalStateException("无法读取当前应用签名证书")
        }

        when (effectiveMode) {
            "apk_privileged" -> {
                verifyApkMatchesCurrentApp(ctx, targetFile, installedSigners)
                state =
                    state.copy(
                        phase = "installing",
                        message = "正在通过系统特权（INSTALL_PACKAGES）免重启静默安装，应用和 :8787 控制台将在数秒内自动重启…",
                        updatedAtMillis = System.currentTimeMillis(),
                    )
                installApkViaPrivilegedInstaller(ctx, targetFile, relaunchActivity)
            }
            "apk_root" -> {
                verifyApkMatchesCurrentApp(ctx, targetFile, installedSigners)
                state =
                    state.copy(
                        phase = "installing",
                        message = "正在通过 Root 免重启覆盖安装，应用和 :8787 控制台将在数秒内自动重启…",
                        updatedAtMillis = System.currentTimeMillis(),
                    )
                installApkViaRoot(ctx, targetFile, relaunchActivity)
            }
            "apk_system_installer" -> {
                verifyApkMatchesCurrentApp(ctx, targetFile, installedSigners)
                openSystemInstaller(ctx, targetFile)
                state =
                    state.copy(
                        phase = "installer_opened",
                        message = "已拉起系统安装器，请在手机屏幕上确认覆盖安装",
                        updatedAtMillis = System.currentTimeMillis(),
                    )
            }
            "magisk_module" -> {
                verifyMagiskZipMatchesCurrentApp(ctx, targetFile, installedSigners)
                state =
                    state.copy(
                        phase = "installing",
                        message = "正在刷入 Magisk/KSU 模块…",
                        updatedAtMillis = System.currentTimeMillis(),
                    )
                val manager = installMagiskModuleViaRoot(probe, targetFile)
                targetFile.delete()
                state =
                    state.copy(
                        phase = "reboot_required",
                        message = "已通过 $manager 刷入模块（v$targetVersion b$targetBuild），重启手机后生效",
                        updatedAtMillis = System.currentTimeMillis(),
                    )
            }
        }
    }

    private fun downloadFile(url: String, target: File, sourceLabel: String): String {
        var current = url
        var hops = 0
        while (true) {
            if (!AppUpdateValidation.isAllowedDownloadUrl(current)) {
                throw IllegalStateException("拒绝从非允许域名下载: $current")
            }
            val connection =
                (URL(current).openConnection() as HttpURLConnection).apply {
                    instanceFollowRedirects = false
                    connectTimeout = 15_000
                    readTimeout = 90_000
                    setRequestProperty("User-Agent", "eSIM-Matrix-Updater")
                }
            try {
                val code = connection.responseCode
                if (code in 300..399) {
                    val location =
                        connection.getHeaderField("Location")
                            ?: throw IllegalStateException("HTTP $code 缺少重定向 Location")
                    current = URL(URL(current), location).toString()
                    if (++hops > MAX_REDIRECTS) {
                        throw IllegalStateException("重定向次数超过 $MAX_REDIRECTS 次")
                    }
                    continue
                }
                if (code !in 200..299) {
                    throw IllegalStateException("下载失败（HTTP $code）")
                }
                val totalBytes = connection.contentLengthLong
                if (totalBytes > AppUpdateValidation.MAX_PACKAGE_BYTES) {
                    throw IllegalStateException("更新包体积超过安全上限（$totalBytes 字节）")
                }

                val digest = MessageDigest.getInstance("SHA-256")
                var written = 0L
                var lastReportMillis = 0L
                connection.inputStream.use { input ->
                    target.outputStream().use { output ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            written += read
                            if (written > AppUpdateValidation.MAX_PACKAGE_BYTES) {
                                throw IllegalStateException("下载体积超过安全上限")
                            }
                            output.write(buffer, 0, read)
                            digest.update(buffer, 0, read)

                            val now = System.currentTimeMillis()
                            if (now - lastReportMillis >= 200L) {
                                lastReportMillis = now
                                val progress =
                                    if (totalBytes > 0) {
                                        (written.toDouble() / totalBytes.toDouble()).coerceIn(0.0, 1.0)
                                    } else {
                                        -1.0
                                    }
                                val mbDone = "%.1f".format(written / (1024.0 * 1024.0))
                                val msg =
                                    if (totalBytes > 0) {
                                        val mbTotal = "%.1f".format(totalBytes / (1024.0 * 1024.0))
                                        "正在从 $sourceLabel 下载：$mbDone / $mbTotal MB"
                                    } else {
                                        "正在从 $sourceLabel 下载：$mbDone MB"
                                    }
                                state =
                                    state.copy(
                                        progress = progress,
                                        downloadedBytes = written,
                                        totalBytes = totalBytes,
                                        message = msg,
                                        updatedAtMillis = now,
                                    )
                            }
                        }
                    }
                }
                state =
                    state.copy(
                        progress = 1.0,
                        downloadedBytes = written,
                        totalBytes = if (totalBytes > 0) totalBytes else written,
                        updatedAtMillis = System.currentTimeMillis(),
                    )
                return digest.digest().joinToString("") { "%02x".format(it) }
            } finally {
                connection.disconnect()
            }
        }
    }

    private fun verifyApkMatchesCurrentApp(
        ctx: Context,
        apkFile: File,
        installedSigners: List<String>,
    ) {
        val archiveInfo = readArchivePackageInfo(ctx, apkFile)
            ?: throw IllegalStateException("无法解析下载的 APK 文件")
        if (archiveInfo.packageName != ctx.packageName) {
            throw IllegalStateException(
                "包名不匹配：期望 ${ctx.packageName}，实际 ${archiveInfo.packageName}",
            )
        }
        val currentVersionCode = currentVersionCode(ctx)
        val archiveVersionCode = packageVersionCode(archiveInfo)
        if (currentVersionCode > 0 && archiveVersionCode < currentVersionCode) {
            throw IllegalStateException(
                "拒绝降级安装（当前 build $currentVersionCode，安装包 build $archiveVersionCode）",
            )
        }
        val archiveSigners = extractSignerSha256s(archiveInfo)
        if (!AppUpdateValidation.matchesAnySigner(archiveSigners, installedSigners)) {
            throw IllegalStateException("APK 签名证书与当前应用不一致，已拒绝安装")
        }
    }

    private fun verifyMagiskZipMatchesCurrentApp(
        ctx: Context,
        zipFile: File,
        installedSigners: List<String>,
    ) {
        val embeddedApk = File(ctx.cacheDir, "app_updates/verify_embedded.apk")
        try {
            ZipFile(zipFile).use { archive ->
                val propEntry =
                    archive.getEntry("module.prop")
                        ?: throw IllegalStateException("Magisk 压缩包缺少 module.prop")
                val propText =
                    archive.getInputStream(propEntry).bufferedReader().use { it.readText() }
                val props = AppUpdateValidation.parseModuleProp(propText)
                val propError = AppUpdateValidation.validateModuleProp(props)
                if (propError != null) {
                    throw IllegalStateException("Magisk 模块校验失败: $propError")
                }

                val apkEntry =
                    archive.getEntry(AppUpdateValidation.MODULE_APK_ENTRY)
                        ?: throw IllegalStateException("Magisk 压缩包缺少内置特权 APK")
                if (embeddedApk.exists()) embeddedApk.delete()
                var extracted = 0L
                archive.getInputStream(apkEntry).use { input ->
                    embeddedApk.outputStream().use { output ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            extracted += read
                            if (extracted > AppUpdateValidation.MAX_PACKAGE_BYTES) {
                                throw IllegalStateException("模块内置 APK 超出体积限制")
                            }
                            output.write(buffer, 0, read)
                        }
                    }
                }
            }
            verifyApkMatchesCurrentApp(ctx, embeddedApk, installedSigners)
        } finally {
            if (embeddedApk.exists()) embeddedApk.delete()
        }
    }

    private fun installApkViaRoot(
        ctx: Context,
        apkFile: File,
        relaunchActivity: Boolean,
    ) {
        stageFileAsRoot(apkFile, STAGED_UPDATE_APK, "644")
        val serviceComponent =
            if (BuildConfig.FLAVOR in setOf("m", "privileged")) {
                "${ctx.packageName}/io.github.hg552.esimmatrix.RemoteGatewayForegroundService"
            } else {
                null
            }
        val activityComponent = "${ctx.packageName}/io.github.hg552.esimmatrix.MainActivity"
        val script =
            AppUpdateValidation.buildDetachedApkInstallScript(
                stagedApkPath = STAGED_UPDATE_APK,
                scriptPath = STAGED_APPLY_SCRIPT,
                packageName = ctx.packageName,
                serviceComponent = serviceComponent,
                activityComponent = activityComponent,
                relaunchActivity = relaunchActivity,
            )
        writeRootFile(script.toByteArray(Charsets.UTF_8), STAGED_APPLY_SCRIPT, "700")

        val launch =
            runSuCommand(
                "if command -v setsid >/dev/null 2>&1; then " +
                    "setsid /system/bin/sh $STAGED_APPLY_SCRIPT >$STAGED_APPLY_LOG 2>&1 </dev/null & " +
                    "else nohup /system/bin/sh $STAGED_APPLY_SCRIPT >$STAGED_APPLY_LOG 2>&1 </dev/null & fi",
                timeoutSeconds = 10,
            )
        if (launch.exitCode != 0) {
            throw IllegalStateException("启动 Root 安装脚本失败: ${launch.output.ifBlank { "rc=${launch.exitCode}" }}")
        }
        apkFile.delete()

        // Wait while the detached script runs `pm install -r`. On success Android
        // replaces and terminates our process mid-wait; if the script finishes and
        // we are still alive, surface the recorded install error instead of hanging.
        val deadline = System.currentTimeMillis() + 30_000L
        while (System.currentTimeMillis() < deadline) {
            Thread.sleep(1_000L)
            val check =
                runSuCommand(
                    "if [ -f $STAGED_APPLY_SCRIPT ]; then echo RUNNING; else echo DONE; cat $STAGED_APPLY_LOG 2>/dev/null; fi",
                    timeoutSeconds = 5,
                )
            if (check.output.startsWith("DONE")) {
                val logText = check.output.removePrefix("DONE").trim()
                if (!logText.contains("Success", ignoreCase = true)) {
                    throw IllegalStateException(
                        "Root 覆盖安装失败: ${logText.ifBlank { "未知错误，请检查 Magisk 授权或改用系统安装器" }}",
                    )
                }
                return
            }
        }
    }

    private fun installMagiskModuleViaRoot(
        probe: RootProbeResult,
        zipFile: File,
    ): String {
        val selected =
            AppUpdateValidation.selectModuleInstallCommand(
                magiskPath = probe.magiskPath,
                ksudPath = probe.ksudPath,
                apdPath = probe.apdPath,
                zipPath = STAGED_MODULE_ZIP,
            ) ?: throw IllegalStateException("未找到 magisk / ksud / apd 命令行工具")

        stageFileAsRoot(zipFile, STAGED_MODULE_ZIP, "644")
        try {
            val res = runSuCommand(selected.second, timeoutSeconds = 120)
            if (res.exitCode != 0) {
                throw IllegalStateException(
                    "模块刷入失败（${selected.first}, rc=${res.exitCode}）: ${res.output.take(300)}",
                )
            }
            return selected.first
        } finally {
            runCatching { runSuCommand("rm -f $STAGED_MODULE_ZIP", timeoutSeconds = 5) }
        }
    }

    private fun installApkViaPrivilegedInstaller(
        ctx: Context,
        apkFile: File,
        relaunchActivity: Boolean,
    ) {
        val installer = ctx.packageManager.packageInstaller
        val params =
            PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
                setAppPackageName(ctx.packageName)
                setSize(apkFile.length())
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    setInstallReason(PackageManager.INSTALL_REASON_USER)
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
                }
            }

        var sessionId = -1
        var committed = false
        var preserveApkForSystemInstaller = false
        val resultRef = AtomicReference<AppUpdateInstallReceiver.InstallCallbackResult?>()
        val latch = CountDownLatch(1)

        fun tryFallbackFromPrivileged(
            reasonLog: String,
            confirmIntent: Intent? = null,
            abandonSession: Boolean = false,
            fallbackErrorMessage: String,
        ) {
            AppUpdateInstallReceiver.clearPendingRelaunch(ctx)
            val fallbackProbe = probeRootEnvironment(forceRefresh = true)
            val fallbackMode =
                AppUpdateValidation.selectPrivilegedFallbackMode(
                    hasRoot = fallbackProbe.hasRoot && apkFile.exists(),
                    hasConfirmIntent = confirmIntent != null,
                    canRequestPackageInstalls = canRequestPackageInstalls(ctx) && apkFile.exists(),
                )
            when (fallbackMode) {
                "apk_root" -> {
                    if (abandonSession && sessionId >= 0) {
                        runCatching { installer.abandonSession(sessionId) }
                    }
                    Log.w(TAG, "$reasonLog; falling back to Root install")
                    state =
                        state.copy(
                            mode = "apk_root",
                            phase = "installing",
                            message = "系统 ROM 拦截了特权静默安装，已自动切换为 Root 免重启覆盖安装…",
                            updatedAtMillis = System.currentTimeMillis(),
                        )
                    installApkViaRoot(ctx, apkFile, relaunchActivity)
                }
                "confirm_intent" -> {
                    val intent = confirmIntent ?: throw IllegalStateException(fallbackErrorMessage)
                    Log.w(TAG, "$reasonLog; launching PackageInstaller confirmation UI")
                    intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    launchIntentOnMain(ctx, intent)
                    state =
                        state.copy(
                            phase = "installer_opened",
                            message = "当前系统 ROM 限制了特权静默安装，已拉起确认界面（授予 Root 可完全绕过）",
                            updatedAtMillis = System.currentTimeMillis(),
                        )
                }
                "apk_system_installer" -> {
                    if (abandonSession && sessionId >= 0) {
                        runCatching { installer.abandonSession(sessionId) }
                    }
                    Log.w(TAG, "$reasonLog; falling back to system installer UI")
                    openSystemInstaller(ctx, apkFile)
                    preserveApkForSystemInstaller = true
                    state =
                        state.copy(
                            mode = "apk_system_installer",
                            phase = "installer_opened",
                            message = "当前系统 ROM 限制了特权静默安装，已自动拉起系统安装器确认界面（授予 Root 可完全静默）",
                            updatedAtMillis = System.currentTimeMillis(),
                        )
                }
                else -> throw IllegalStateException(fallbackErrorMessage)
            }
        }

        try {
            try {
                sessionId = installer.createSession(params)
                AppUpdateInstallReceiver.registerCallback(sessionId) { cb ->
                    resultRef.set(cb)
                    latch.countDown()
                }
                if (relaunchActivity) {
                    AppUpdateInstallReceiver.markPendingRelaunch(ctx)
                } else {
                    AppUpdateInstallReceiver.clearPendingRelaunch(ctx)
                }

                installer.openSession(sessionId).use { session ->
                    session.openWrite("base.apk", 0L, apkFile.length()).use { out ->
                        apkFile.inputStream().use { input ->
                            input.copyTo(out, bufferSize = 64 * 1024)
                        }
                        session.fsync(out)
                    }
                    val callbackIntent =
                        Intent(ctx, AppUpdateInstallReceiver::class.java).apply {
                            action = AppUpdateInstallReceiver.ACTION_INSTALL_STATUS
                        }
                    val piFlags =
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
                        } else {
                            PendingIntent.FLAG_UPDATE_CURRENT
                        }
                    val pendingIntent =
                        PendingIntent.getBroadcast(ctx, sessionId, callbackIntent, piFlags)
                    session.commit(pendingIntent.intentSender)
                    committed = true
                }
            } catch (e: SecurityException) {
                tryFallbackFromPrivileged(
                    reasonLog = "Privileged PackageInstaller threw SecurityException (${e.message})",
                    abandonSession = !committed,
                    fallbackErrorMessage =
                        "系统特权静默安装被 ROM 拒绝（${e.message ?: "SecurityException"}）；请授予 App Root 权限或开启「安装未知应用」后重试",
                )
                return
            }

            // On silent success Android kills and replaces our process mid-wait;
            // MY_PACKAGE_REPLACED + AppUpdateInstallReceiver bring :8787 back online.
            val received = latch.await(45, TimeUnit.SECONDS)
            if (!received) {
                runCatching { installer.abandonSession(sessionId) }
                throw IllegalStateException("系统特权静默安装超时，请重试或改用 Root 静默安装")
            }
            val res = resultRef.get() ?: return
            when {
                res.status == PackageInstaller.STATUS_SUCCESS -> return
                AppUpdateValidation.shouldFallbackFromPrivilegedInstall(
                    res.status,
                    res.statusMessage,
                ) -> {
                    val formatted =
                        AppUpdateValidation.formatPackageInstallerFailure(
                            res.status,
                            res.statusMessage,
                        )
                    val baseError =
                        if (res.status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                            "当前系统 ROM 要求人工确认安装，且未开启「安装未知应用」或 Root 授权"
                        } else {
                            "$formatted（当前系统 ROM 如 MIUI/HyperOS 限制非系统签名特权静默安装，请授予 Root 权限或开启「安装未知应用」后重试）"
                        }
                    tryFallbackFromPrivileged(
                        reasonLog =
                            "Privileged PackageInstaller rejected (status=${res.status}, msg=${res.statusMessage ?: ""})",
                        confirmIntent =
                            if (res.status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                                res.confirmIntent
                            } else {
                                null
                            },
                        abandonSession = res.status == PackageInstaller.STATUS_PENDING_USER_ACTION,
                        fallbackErrorMessage = baseError,
                    )
                    return
                }
                else -> {
                    AppUpdateInstallReceiver.clearPendingRelaunch(ctx)
                    throw IllegalStateException(
                        AppUpdateValidation.formatPackageInstallerFailure(
                            res.status,
                            res.statusMessage,
                        ),
                    )
                }
            }
        } catch (e: Throwable) {
            if (!committed && sessionId >= 0) {
                runCatching { installer.abandonSession(sessionId) }
            }
            AppUpdateInstallReceiver.clearPendingRelaunch(ctx)
            throw e
        } finally {
            if (sessionId >= 0) {
                AppUpdateInstallReceiver.unregisterCallback(sessionId)
            }
            if (!preserveApkForSystemInstaller && apkFile.exists()) {
                apkFile.delete()
            }
        }
    }

    private fun openSystemInstaller(ctx: Context, apkFile: File) {
        val uri = FileProvider.getUriForFile(ctx, "${ctx.packageName}.app_update", apkFile)
        val intent =
            Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                if (activity == null) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        systemInstallerPackage(ctx)?.let { intent.setPackage(it) }
        launchIntentOnMain(ctx, intent)
    }

    private fun launchIntentOnMain(ctx: Context, intent: Intent) {
        val errorRef = arrayOfNulls<Throwable>(1)
        val latch = CountDownLatch(1)
        main.post {
            try {
                (activity ?: ctx).startActivity(intent)
            } catch (e: ActivityNotFoundException) {
                errorRef[0] = IllegalStateException("未找到系统应用安装器", e)
            } catch (e: Throwable) {
                errorRef[0] = e
            } finally {
                latch.countDown()
            }
        }
        latch.await(10, TimeUnit.SECONDS)
        errorRef[0]?.let { throw it }
    }

    private fun handleRebootDevice(result: MethodChannel.Result) {
        probeExecutor.execute {
            val res =
                runCatching {
                    val probe = probeRootEnvironment(forceRefresh = true)
                    if (!probe.hasRoot) {
                        throw IllegalStateException("未获取 Root 权限，无法重启设备")
                    }
                    val cmd =
                        runSuCommand(
                            "if command -v setsid >/dev/null 2>&1; then " +
                                "setsid /system/bin/sh -c 'sleep 1; svc power reboot || reboot' >/dev/null 2>&1 </dev/null & " +
                                "else nohup /system/bin/sh -c 'sleep 1; svc power reboot || reboot' >/dev/null 2>&1 </dev/null & fi",
                            timeoutSeconds = 5,
                        )
                    if (cmd.exitCode != 0) {
                        throw IllegalStateException("重启指令执行失败: ${cmd.output}")
                    }
                    true
                }
            main.post {
                res.fold(
                    onSuccess = { result.success(mapOf("rebooting" to true)) },
                    onFailure = {
                        result.error("REBOOT_FAILED", it.message ?: "reboot failed", null)
                    },
                )
            }
        }
    }

    private fun collectCapabilities(ctx: Context): Map<String, Any?> {
        val pkgInfo = currentPackageInfo(ctx)
        val appFlags = pkgInfo?.applicationInfo?.flags ?: 0
        val isSystemApp = (appFlags and ApplicationInfo.FLAG_SYSTEM) != 0
        val isUpdatedSystemApp = (appFlags and ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) != 0
        val privilegedInstall = canPrivilegedInstall(ctx)
        val probe = probeRootEnvironment()
        val moduleManager =
            when {
                AppUpdateValidation.isSafeShellToken(probe.magiskPath) -> "magisk"
                AppUpdateValidation.isSafeShellToken(probe.ksudPath) -> "kernelsu"
                AppUpdateValidation.isSafeShellToken(probe.apdPath) -> "apatch"
                else -> null
            }
        val installedTemplateSha = probe.moduleTemplateSha256 ?: readSystemTemplateSha256()
        return mapOf(
            "packageName" to ctx.packageName,
            "versionName" to (pkgInfo?.versionName ?: ""),
            "versionCode" to (pkgInfo?.let { packageVersionCode(it) } ?: 0L),
            "canRequestPackageInstalls" to canRequestPackageInstalls(ctx),
            "canPrivilegedInstall" to privilegedInstall,
            "canSilentInstall" to (privilegedInstall || probe.hasRoot),
            "hasRoot" to probe.hasRoot,
            "rootManager" to moduleManager,
            "canInstallMagiskModule" to (probe.hasRoot && moduleManager != null),
            "isSystemApp" to isSystemApp,
            "isUpdatedSystemApp" to isUpdatedSystemApp,
            "installedModuleVersion" to probe.moduleProps["version"],
            "installedModuleVersionCode" to probe.moduleProps["versionCode"]?.toIntOrNull(),
            "installedModuleUpdateJson" to probe.moduleProps["updateJson"],
            "installedModuleTemplateSha256" to installedTemplateSha,
        )
    }

    private fun canPrivilegedInstall(ctx: Context): Boolean =
        runCatching {
            ctx.checkSelfPermission(Manifest.permission.INSTALL_PACKAGES) ==
                PackageManager.PERMISSION_GRANTED
        }.getOrDefault(false)

    private fun readSystemTemplateSha256(): String? =
        runCatching {
            val file = File(SYSTEM_TEMPLATE_SHA256_PATH)
            if (!file.isFile || !file.canRead()) return@runCatching null
            AppUpdateValidation.normalizeSha256(file.readText(Charsets.UTF_8))
        }.getOrNull()

    private fun probeRootEnvironment(forceRefresh: Boolean = false): RootProbeResult {
        var waitLatch: CountDownLatch? = null
        var ownLatch: CountDownLatch? = null
        synchronized(rootProbeLock) {
            val cached = cachedRootProbe
            val now = System.currentTimeMillis()
            if (!forceRefresh &&
                cached != null &&
                AppUpdateValidation.isRootProbeCacheValid(
                    cachedAtMillis = cachedRootProbeAtMillis,
                    nowMillis = now,
                    hadRoot = cached.hasRoot,
                )
            ) {
                return cached
            }
            val existingLatch = inFlightRootProbeLatch
            if (existingLatch != null) {
                waitLatch = existingLatch
            } else {
                val created = CountDownLatch(1)
                inFlightRootProbeLatch = created
                ownLatch = created
            }
        }
        val activeWait = waitLatch
        if (activeWait != null) {
            runCatching { activeWait.await(3500, TimeUnit.MILLISECONDS) }
            val joined = cachedRootProbe
            if (joined != null && (!forceRefresh || joined.hasRoot)) {
                return joined
            }
            if (!forceRefresh) {
                return RootProbeResult(hasRoot = false)
            }
            return executeRootProbeAndCache()
        }
        val latchToRelease = ownLatch
        return try {
            executeRootProbeAndCache()
        } finally {
            synchronized(rootProbeLock) {
                if (latchToRelease != null && inFlightRootProbeLatch === latchToRelease) {
                    inFlightRootProbeLatch = null
                }
            }
            latchToRelease?.countDown()
        }
    }

    private fun executeRootProbeAndCache(): RootProbeResult {
        val result = executeRootProbeOnce()
        synchronized(rootProbeLock) {
            cachedRootProbe = result
            cachedRootProbeAtMillis = System.currentTimeMillis()
        }
        return result
    }

    private fun executeRootProbeOnce(): RootProbeResult {
        val su = resolveSuBinary()
        val script =
            """
            ID=$(id -u 2>/dev/null)
            echo "UID=${'$'}ID"
            if [ "${'$'}ID" != "0" ]; then exit 0; fi
            for b in /debug_ramdisk/magisk /sbin/magisk /system/bin/magisk /data/adb/magisk/magisk64 /data/adb/magisk/magisk32; do
              if [ -x "${'$'}b" ]; then echo "MAGISK=${'$'}b"; break; fi
            done
            if command -v magisk >/dev/null 2>&1; then echo "MAGISK_CMD=$(command -v magisk)"; fi
            for b in /data/adb/ksud /system/bin/ksud /usr/bin/ksud; do
              if [ -x "${'$'}b" ]; then echo "KSUD=${'$'}b"; break; fi
            done
            for b in /data/adb/apd /system/bin/apd /usr/bin/apd; do
              if [ -x "${'$'}b" ]; then echo "APD=${'$'}b"; break; fi
            done
            if [ -f /data/adb/modules/nekokolpa2_pvg/module.prop ]; then
              echo "MOD_PROP_BEGIN"
              cat /data/adb/modules/nekokolpa2_pvg/module.prop
              echo "MOD_PROP_END"
            fi
            if [ -f /data/adb/modules/nekokolpa2_pvg/template_sha256 ]; then
              echo "MOD_TPL=$(tr -d '\r\n ' < /data/adb/modules/nekokolpa2_pvg/template_sha256)"
            fi
            """.trimIndent()
        val res = runSuCommand(script, suBinary = su, timeoutSeconds = 3)
        if (res.exitCode != 0 || res.output.isBlank()) {
            return RootProbeResult(hasRoot = false)
        }
        var isRoot = false
        var magiskPath: String? = null
        var ksudPath: String? = null
        var apdPath: String? = null
        var moduleTemplateSha256: String? = null
        val propLines = StringBuilder()
        var inProp = false
        for (line in res.output.lineSequence()) {
            val trimmed = line.trim()
            when {
                trimmed == "MOD_PROP_BEGIN" -> inProp = true
                trimmed == "MOD_PROP_END" -> inProp = false
                inProp -> propLines.appendLine(line)
                trimmed == "UID=0" -> isRoot = true
                trimmed.startsWith("MAGISK=") ->
                    magiskPath = magiskPath ?: trimmed.removePrefix("MAGISK=").trim().takeIf(String::isNotEmpty)
                trimmed.startsWith("MAGISK_CMD=") ->
                    magiskPath = magiskPath ?: trimmed.removePrefix("MAGISK_CMD=").trim().takeIf(String::isNotEmpty)
                trimmed.startsWith("KSUD=") ->
                    ksudPath = ksudPath ?: trimmed.removePrefix("KSUD=").trim().takeIf(String::isNotEmpty)
                trimmed.startsWith("APD=") ->
                    apdPath = apdPath ?: trimmed.removePrefix("APD=").trim().takeIf(String::isNotEmpty)
                trimmed.startsWith("MOD_TPL=") ->
                    moduleTemplateSha256 =
                        AppUpdateValidation.normalizeSha256(trimmed.removePrefix("MOD_TPL="))
            }
        }
        if (!isRoot) return RootProbeResult(hasRoot = false)
        return RootProbeResult(
            hasRoot = true,
            magiskPath = magiskPath,
            ksudPath = ksudPath,
            apdPath = apdPath,
            moduleProps = AppUpdateValidation.parseModuleProp(propLines.toString()),
            moduleTemplateSha256 = moduleTemplateSha256,
        )
    }

    private fun stageFileAsRoot(source: File, destPath: String, mode: String) {
        require(AppUpdateValidation.isSafeShellToken(destPath))
        val su = resolveSuBinary()
        val process =
            ProcessBuilder(su, "-c", "cat > $destPath && chmod $mode $destPath")
                .redirectErrorStream(true)
                .start()
        val outBuilder = StringBuilder()
        val reader = startDrainThread(process, outBuilder)
        try {
            source.inputStream().use { input ->
                process.outputStream.use { output ->
                    input.copyTo(output, bufferSize = 64 * 1024)
                }
            }
            val finished = waitForProcess(process, 60)
            if (!finished) {
                destroyProcessQuietly(process)
                reader.join(500)
                throw IllegalStateException("复制更新包到 $destPath 超时")
            }
            reader.join(1000)
            if (process.exitValue() != 0) {
                throw IllegalStateException(
                    "复制更新包失败 (rc=${process.exitValue()}): ${outBuilder.toString().trim()}",
                )
            }
        } finally {
            runCatching { process.destroy() }
        }
    }

    private fun writeRootFile(bytes: ByteArray, destPath: String, mode: String) {
        require(AppUpdateValidation.isSafeShellToken(destPath))
        val su = resolveSuBinary()
        val process =
            ProcessBuilder(su, "-c", "cat > $destPath && chmod $mode $destPath")
                .redirectErrorStream(true)
                .start()
        val outBuilder = StringBuilder()
        val reader = startDrainThread(process, outBuilder)
        try {
            process.outputStream.use { it.write(bytes) }
            val finished = waitForProcess(process, 10)
            if (!finished) {
                destroyProcessQuietly(process)
                reader.join(500)
                throw IllegalStateException("写入脚本 $destPath 超时")
            }
            reader.join(1000)
            if (process.exitValue() != 0) {
                throw IllegalStateException(
                    "写入脚本失败 (rc=${process.exitValue()}): ${outBuilder.toString().trim()}",
                )
            }
        } finally {
            runCatching { process.destroy() }
        }
    }

    private fun startDrainThread(process: Process, outBuilder: StringBuilder): Thread =
        Thread {
            runCatching {
                process.inputStream.bufferedReader().use { br ->
                    val buf = CharArray(4096)
                    while (true) {
                        val n = br.read(buf)
                        if (n < 0) break
                        if (outBuilder.length < 32_768) {
                            outBuilder.append(buf, 0, n)
                        }
                    }
                }
            }
        }.apply {
            isDaemon = true
            start()
        }

    private fun runSuCommand(
        command: String,
        suBinary: String = resolveSuBinary(),
        timeoutSeconds: Long = 15,
    ): ShellResult =
        try {
            val process =
                ProcessBuilder(suBinary, "-c", command)
                    .redirectErrorStream(true)
                    .start()
            val outBuilder = StringBuilder()
            val reader =
                Thread {
                    runCatching {
                        process.inputStream.bufferedReader().use { br ->
                            val buf = CharArray(4096)
                            while (true) {
                                val n = br.read(buf)
                                if (n < 0) break
                                if (outBuilder.length < 32_768) {
                                    outBuilder.append(buf, 0, n)
                                }
                            }
                        }
                    }
                }.apply {
                    isDaemon = true
                    start()
                }
            val finished = waitForProcess(process, timeoutSeconds)
            if (!finished) {
                destroyProcessQuietly(process)
                reader.join(500)
                ShellResult(-1, "command timed out after ${timeoutSeconds}s")
            } else {
                reader.join(1000)
                ShellResult(process.exitValue(), outBuilder.toString().trim())
            }
        } catch (e: Throwable) {
            ShellResult(-1, e.message ?: e.javaClass.simpleName)
        }

    private fun waitForProcess(process: Process, timeoutSeconds: Long): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            return process.waitFor(timeoutSeconds, TimeUnit.SECONDS)
        }
        val latch = CountDownLatch(1)
        val waiter =
            Thread {
                runCatching { process.waitFor() }
                latch.countDown()
            }.apply {
                isDaemon = true
                start()
            }
        val done = latch.await(timeoutSeconds, TimeUnit.SECONDS)
        if (!done) {
            waiter.interrupt()
        }
        return done
    }

    private fun destroyProcessQuietly(process: Process) {
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                process.destroyForcibly()
            } else {
                process.destroy()
            }
        }
    }

    private fun resolveSuBinary(): String =
        runCatching {
            listOf(
                "/debug_ramdisk/su",
                "/sbin/su",
                "/system_ext/bin/su",
                "/system/bin/su",
                "/system/xbin/su",
                "/su/bin/su",
            ).firstOrNull { File(it).exists() } ?: "su"
        }.getOrDefault("su")

    @Suppress("DEPRECATION")
    private fun currentPackageInfo(ctx: Context): PackageInfo? =
        runCatching {
            val flags =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    PackageManager.GET_SIGNING_CERTIFICATES
                } else {
                    PackageManager.GET_SIGNATURES
                }
            ctx.packageManager.getPackageInfo(ctx.packageName, flags)
        }.getOrNull()

    private fun currentVersionCode(ctx: Context): Long =
        currentPackageInfo(ctx)?.let { packageVersionCode(it) } ?: 0L

    @Suppress("DEPRECATION")
    private fun readArchivePackageInfo(ctx: Context, apk: File): PackageInfo? =
        runCatching {
            val flags =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    PackageManager.GET_SIGNING_CERTIFICATES
                } else {
                    PackageManager.GET_SIGNATURES
                }
            ctx.packageManager.getPackageArchiveInfo(apk.absolutePath, flags)
        }.getOrNull()

    @Suppress("DEPRECATION")
    private fun packageVersionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            info.versionCode.toLong()
        }

    private fun installedSignerSha256s(ctx: Context): List<String> =
        extractSignerSha256s(currentPackageInfo(ctx))

    @Suppress("DEPRECATION")
    private fun extractSignerSha256s(info: PackageInfo?): List<String> {
        if (info == null) return emptyList()
        val signatures =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val signing = info.signingInfo ?: return emptyList()
                if (signing.hasMultipleSigners()) {
                    signing.apkContentsSigners
                } else {
                    signing.signingCertificateHistory?.takeIf { it.isNotEmpty() }
                        ?: signing.apkContentsSigners
                }
            } else {
                info.signatures
            } ?: return emptyList()
        val md = MessageDigest.getInstance("SHA-256")
        return signatures
            .map { sig ->
                md.reset()
                md.digest(sig.toByteArray()).joinToString("") { "%02x".format(it) }
            }
            .distinct()
    }

    private fun canRequestPackageInstalls(ctx: Context): Boolean =
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                ctx.packageManager.canRequestPackageInstalls()
            } else {
                true
            }
        }.getOrDefault(false)

    private fun systemInstallerPackage(ctx: Context): String? =
        INSTALLER_PACKAGES.firstOrNull { pkg ->
            try {
                ctx.packageManager.getPackageInfo(pkg, 0)
                true
            } catch (_: Throwable) {
                false
            }
        }

    private fun openUnknownSourcesSettings(ctx: Context, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            result.success("not_needed")
            return
        }
        openUnknownSourcesOreo(ctx, result)
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun openUnknownSourcesOreo(ctx: Context, result: MethodChannel.Result) {
        val intent =
            Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:${ctx.packageName}"),
            ).also { if (activity == null) it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
        try {
            (activity ?: ctx).startActivity(intent)
            result.success("settings_opened")
        } catch (e: Throwable) {
            result.error("NO_SETTINGS", e.message, null)
        }
    }

    private data class ShellResult(val exitCode: Int, val output: String)

    private data class RootProbeResult(
        val hasRoot: Boolean,
        val magiskPath: String? = null,
        val ksudPath: String? = null,
        val apdPath: String? = null,
        val moduleProps: Map<String, String> = emptyMap(),
        val moduleTemplateSha256: String? = null,
    )

    private data class UpdateJobState(
        val phase: String = "idle",
        val mode: String = "",
        val progress: Double = 0.0,
        val downloadedBytes: Long = 0L,
        val totalBytes: Long = -1L,
        val message: String = "",
        val error: String? = null,
        val targetVersion: String = "",
        val targetBuild: Int = 0,
        val updatedAtMillis: Long = 0L,
    ) {
        fun toMap(): Map<String, Any?> =
            mapOf(
                "phase" to phase,
                "mode" to mode,
                "progress" to progress,
                "downloadedBytes" to downloadedBytes,
                "totalBytes" to totalBytes,
                "message" to message,
                "error" to error,
                "targetVersion" to targetVersion,
                "targetBuild" to targetBuild,
                "updatedAtMillis" to updatedAtMillis,
            )
    }

    private companion object {
        private const val TAG = "AppUpdaterPlugin"
        private const val CHANNEL = "io.github.hg552.esimmatrix/app_updater"
        private const val MAX_REDIRECTS = 5
        private const val STAGED_UPDATE_APK = "/data/local/tmp/esim_matrix_update.apk"
        private const val STAGED_APPLY_SCRIPT = "/data/local/tmp/esim_matrix_apply.sh"
        private const val STAGED_APPLY_LOG = "/data/local/tmp/esim_matrix_apply.log"
        private const val STAGED_MODULE_ZIP = "/data/local/tmp/esim_matrix_module.zip"
        private const val SYSTEM_TEMPLATE_SHA256_PATH = "/system/etc/esim_matrix_template_sha256"
        private val INSTALLER_PACKAGES =
            listOf(
                "com.google.android.packageinstaller",
                "com.android.packageinstaller",
            )
    }
}
