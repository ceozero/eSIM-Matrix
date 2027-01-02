package io.github.hg552.esimmatrix

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AppUpdateValidationTest {
    @Test
    fun allowsHttpsCnbAndGithubReleaseAndAssetHosts() {
        listOf(
            "https://cnb.cool/ceozero/eSIM-Matrix/-/releases/download/v1.4.9%2B155/app.apk",
            "https://asset.cnb.cool/assets/t/1m1713Fv6nUdLIvLo0SeCnuwTPE",
            "https://assets.cnb.cool/file.zip",
            "https://github.com/ceozero/eSIM-Matrix/releases/download/v1.4.8%2B152/app.apk",
            "https://objects.githubusercontent.com/github-production-release-asset/foo.apk?sig=1",
            "https://release-assets.githubusercontent.com/asset.zip",
            "https://raw.githubusercontent.com/ceozero/eSIM-Matrix/main/update_feed.json",
        ).forEach { url ->
            assertTrue("expected allowed: $url", AppUpdateValidation.isAllowedDownloadUrl(url))
        }
    }

    @Test
    fun rejectsInsecureOrForeignHostsAndUserinfoSpoofing() {
        listOf(
            null,
            "",
            "http://cnb.cool/ceozero/eSIM-Matrix/-/releases/download/v1/app.apk",
            "https://cnb.cool.evil.example/app.apk",
            "https://cnb.cool@evil.example/app.apk",
            "http://github.com/ceozero/eSIM-Matrix/releases/download/v1/app.apk",
            "https://evil.example/app.apk",
            "https://github.com.evil.example/app.apk",
            "https://github.com@evil.example/app.apk",
            "https://user@github.com/app.apk",
        ).forEach { url ->
            assertFalse("expected rejected: $url", AppUpdateValidation.isAllowedDownloadUrl(url))
        }
    }

    @Test
    fun sanitizesCandidateUrlsPreservingCnbFirstGithubFallbackOrder() {
        val cnb = "https://cnb.cool/ceozero/eSIM-Matrix/-/releases/download/v1.4.9%2B155/app.apk"
        val gh = "https://github.com/ceozero/eSIM-Matrix/releases/download/v1.4.9%2B155/app.apk"
        val evil = "https://evil.example/app.apk"
        assertEquals(
            listOf(cnb, gh),
            AppUpdateValidation.sanitizeCandidateUrls(cnb, listOf(cnb, evil, gh, cnb)),
        )
        assertEquals("CNB", AppUpdateValidation.describeMirrorHost(cnb))
        assertEquals("CNB", AppUpdateValidation.describeMirrorHost("https://asset.cnb.cool/assets/t/abc"))
        assertEquals("GitHub", AppUpdateValidation.describeMirrorHost(gh))
    }

    @Test
    fun validatesPackageSizeRangeForPrivilegedBuilds() {
        assertFalse(AppUpdateValidation.isPlausiblePackageSize(0))
        assertFalse(AppUpdateValidation.isPlausiblePackageSize(50_000))
        assertTrue(AppUpdateValidation.isPlausiblePackageSize(33_260_921))
        assertTrue(AppUpdateValidation.isPlausiblePackageSize(62_794_901))
        assertFalse(AppUpdateValidation.isPlausiblePackageSize(AppUpdateValidation.MAX_PACKAGE_BYTES + 1))
    }

    @Test
    fun verifiesOptionalSha256Digest() {
        val digest = "a".repeat(64)
        assertTrue(AppUpdateValidation.matchesExpectedSha256(digest, null))
        assertTrue(AppUpdateValidation.matchesExpectedSha256(digest, "   "))
        assertTrue(AppUpdateValidation.matchesExpectedSha256(digest, "A".repeat(64)))
        assertFalse(AppUpdateValidation.matchesExpectedSha256(digest, "b".repeat(64)))
        assertFalse(AppUpdateValidation.matchesExpectedSha256(digest, "short"))
    }

    @Test
    fun matchesSignerCaseInsensitivelyAndRejectsForeignSigner() {
        val mine = listOf("AABBCCDD")
        assertTrue(AppUpdateValidation.matchesAnySigner(listOf("aabbccdd"), mine))
        assertFalse(AppUpdateValidation.matchesAnySigner(listOf("11223344"), mine))
        assertFalse(AppUpdateValidation.matchesAnySigner(listOf("aabbccdd"), emptyList()))
    }

    @Test
    fun parsesAndValidatesMagiskModuleProp() {
        val prop =
            """
            # comment
            id=nekokolpa2_pvg
            name=eSIM-Matrix Rooted
            version=v1.4.8
            versionCode=152
            updateJson=https://github.com/ceozero/eSIM-Matrix/releases/latest/download/magisk_update.json
            """.trimIndent()
        val parsed = AppUpdateValidation.parseModuleProp(prop)
        assertEquals("nekokolpa2_pvg", parsed["id"])
        assertEquals("152", parsed["versionCode"])
        assertNull(AppUpdateValidation.validateModuleProp(parsed))

        assertNotNull(AppUpdateValidation.validateModuleProp(parsed + ("id" to "other_mod")))
        assertNotNull(AppUpdateValidation.validateModuleProp(parsed + ("versionCode" to "abc")))
    }

    @Test
    fun selectsRootModuleInstallerInOrderAndBlocksUnsafePaths() {
        assertEquals(
            "magisk" to "/debug_ramdisk/magisk --install-module /data/local/tmp/m.zip",
            AppUpdateValidation.selectModuleInstallCommand(
                magiskPath = "/debug_ramdisk/magisk",
                ksudPath = "/data/adb/ksud",
                apdPath = "/data/adb/apd",
                zipPath = "/data/local/tmp/m.zip",
            ),
        )
        assertEquals(
            "kernelsu" to "/data/adb/ksud module install /data/local/tmp/m.zip",
            AppUpdateValidation.selectModuleInstallCommand(
                magiskPath = null,
                ksudPath = "/data/adb/ksud",
                apdPath = null,
                zipPath = "/data/local/tmp/m.zip",
            ),
        )
        assertEquals(
            "apatch" to "/data/adb/apd module install /data/local/tmp/m.zip",
            AppUpdateValidation.selectModuleInstallCommand(
                magiskPath = null,
                ksudPath = null,
                apdPath = "/data/adb/apd",
                zipPath = "/data/local/tmp/m.zip",
            ),
        )
        assertNull(
            AppUpdateValidation.selectModuleInstallCommand(
                magiskPath = "/sbin/magisk; rm -rf /",
                ksudPath = null,
                apdPath = null,
                zipPath = "/data/local/tmp/m.zip",
            ),
        )
    }

    @Test
    fun buildsDetachedApkInstallScriptWithStreamedInstallAndServiceRecovery() {
        val script =
            AppUpdateValidation.buildDetachedApkInstallScript(
                stagedApkPath = "/data/local/tmp/esim_matrix_update.apk",
                scriptPath = "/data/local/tmp/esim_matrix_apply.sh",
                packageName = "io.github.hg552.esimmatrix.privileged",
                serviceComponent =
                    "io.github.hg552.esimmatrix.privileged/io.github.hg552.esimmatrix.RemoteGatewayForegroundService",
                activityComponent =
                    "io.github.hg552.esimmatrix.privileged/io.github.hg552.esimmatrix.MainActivity",
                relaunchActivity = true,
            )
        assertTrue(script.contains("pm install -r -S"))
        assertTrue(script.contains("am start-foreground-service -n"))
        assertTrue(script.contains("am start -n io.github.hg552.esimmatrix.privileged/io.github.hg552.esimmatrix.MainActivity"))
        assertTrue(script.contains("rm -f /data/local/tmp/esim_matrix_apply.sh"))
    }

    @Test
    fun selectsEffectiveUpdateModePreferringPrivilegedOverRootOverSystemInstaller() {
        assertTrue(AppUpdateValidation.isAllowedUpdateMode("apk_privileged"))
        assertTrue(AppUpdateValidation.isAllowedUpdateMode("apk_root"))
        assertFalse(AppUpdateValidation.isAllowedUpdateMode("bogus"))

        assertEquals(
            "apk_privileged",
            AppUpdateValidation.selectEffectiveUpdateMode(
                requestedMode = "auto",
                canPrivilegedInstall = true,
                hasRoot = false,
            ),
        )
        assertEquals(
            "apk_privileged",
            AppUpdateValidation.selectEffectiveUpdateMode(
                requestedMode = "auto",
                canPrivilegedInstall = true,
                hasRoot = true,
            ),
        )
        assertEquals(
            "apk_root",
            AppUpdateValidation.selectEffectiveUpdateMode(
                requestedMode = "auto",
                canPrivilegedInstall = false,
                hasRoot = true,
            ),
        )
        assertEquals(
            "apk_system_installer",
            AppUpdateValidation.selectEffectiveUpdateMode(
                requestedMode = "auto",
                canPrivilegedInstall = false,
                hasRoot = false,
            ),
        )
        assertEquals(
            "apk_root",
            AppUpdateValidation.selectEffectiveUpdateMode(
                requestedMode = "apk_root",
                canPrivilegedInstall = true,
                hasRoot = true,
            ),
        )
        assertTrue(
            AppUpdateValidation.formatPackageInstallerFailure(5, "INSTALL_FAILED_UPDATE_INCOMPATIBLE")
                .contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE"),
        )
    }

    @Test
    fun detectsOemPrivilegedInstallPolicyRejectionsForFallback() {
        // MIUI/HyperOS PKMSImpl rejection even when INSTALL_PACKAGES is granted
        assertTrue(
            AppUpdateValidation.shouldFallbackFromPrivilegedInstall(
                3,
                "INSTALL_FAILED_ABORTED: Permission denied",
            ),
        )
        assertTrue(AppUpdateValidation.shouldFallbackFromPrivilegedInstall(-1, null))
        assertTrue(
            AppUpdateValidation.shouldFallbackFromPrivilegedInstall(
                2,
                "INSTALL_FAILED_USER_RESTRICTED",
            ),
        )
        assertTrue(
            AppUpdateValidation.shouldFallbackFromPrivilegedInstall(
                1,
                "SecurityException: installer not allowed",
            ),
        )

        // Genuine package/device errors or user cancellations must not silently retry
        assertFalse(AppUpdateValidation.shouldFallbackFromPrivilegedInstall(0, null))
        assertFalse(AppUpdateValidation.shouldFallbackFromPrivilegedInstall(3, "User cancelled"))
        assertFalse(AppUpdateValidation.shouldFallbackFromPrivilegedInstall(4, "INSTALL_PARSE_FAILED"))
        assertFalse(
            AppUpdateValidation.shouldFallbackFromPrivilegedInstall(
                5,
                "INSTALL_FAILED_UPDATE_INCOMPATIBLE",
            ),
        )
        assertFalse(AppUpdateValidation.shouldFallbackFromPrivilegedInstall(6, "No space left"))
        assertFalse(AppUpdateValidation.shouldFallbackFromPrivilegedInstall(7, "ABI mismatch"))
    }

    @Test
    fun ordersPrivilegedInstallFallbacksRootThenConfirmThenSystemInstaller() {
        assertEquals(
            "apk_root",
            AppUpdateValidation.selectPrivilegedFallbackMode(
                hasRoot = true,
                hasConfirmIntent = true,
                canRequestPackageInstalls = true,
            ),
        )
        assertEquals(
            "confirm_intent",
            AppUpdateValidation.selectPrivilegedFallbackMode(
                hasRoot = false,
                hasConfirmIntent = true,
                canRequestPackageInstalls = true,
            ),
        )
        assertEquals(
            "apk_system_installer",
            AppUpdateValidation.selectPrivilegedFallbackMode(
                hasRoot = false,
                hasConfirmIntent = false,
                canRequestPackageInstalls = true,
            ),
        )
        assertNull(
            AppUpdateValidation.selectPrivilegedFallbackMode(
                hasRoot = false,
                hasConfirmIntent = false,
                canRequestPackageInstalls = false,
            ),
        )
    }

    @Test
    fun validatesRootProbeCacheTtlAndClockBounds() {
        assertFalse(AppUpdateValidation.isRootProbeCacheValid(0L, 1_000L, hadRoot = true))
        assertFalse(AppUpdateValidation.isRootProbeCacheValid(5_000L, 4_999L, hadRoot = true))

        assertTrue(AppUpdateValidation.isRootProbeCacheValid(1_000L, 20_999L, hadRoot = true))
        assertFalse(AppUpdateValidation.isRootProbeCacheValid(1_000L, 21_000L, hadRoot = true))

        assertTrue(AppUpdateValidation.isRootProbeCacheValid(1_000L, 8_999L, hadRoot = false))
        assertFalse(AppUpdateValidation.isRootProbeCacheValid(1_000L, 9_000L, hadRoot = false))
    }
}
