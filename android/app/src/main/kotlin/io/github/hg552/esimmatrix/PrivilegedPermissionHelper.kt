package io.github.hg552.esimmatrix

import android.os.IBinder
import kotlin.system.exitProcess

/**
 * Root-invoked helper for allowlisting hard-restricted runtime permissions
 * (`RECEIVE_SMS`, `READ_SMS`, `READ_CALL_LOG`) on Android 10+.
 *
 * Systemless priv-apps mounted into `/system/priv-app` via Magisk/KernelSU
 * bypass PackageInstaller's restricted-permission allowlisting, leaving those
 * permissions flagged with `APPLY_RESTRICTION` so even `pm grant` or the
 * system Settings UI cannot enable them.
 *
 * Magisk's `service.sh` runs this entry point as root via `app_process`:
 *
 *     CLASSPATH=<apk_path> app_process /system/bin \
 *         io.github.hg552.esimmatrix.PrivilegedPermissionHelper <pkg> [userId] [perm...]
 *
 * Reflection avoids hardcoding Binder transaction codes, which differ across
 * Android versions and OEM ROMs.
 */
class PrivilegedPermissionHelper {
    companion object {
        private const val DEFAULT_PACKAGE = "io.github.hg552.esimmatrix.privileged"
        private const val FLAG_PERMISSION_WHITELIST_SYSTEM = 1 shl 0
        private const val FLAG_PERMISSION_WHITELIST_INSTALLER = 1 shl 2
        private val DEFAULT_PERMISSIONS = listOf(
            "android.permission.RECEIVE_SMS",
            "android.permission.READ_SMS",
            "android.permission.SEND_SMS",
            "android.permission.READ_CALL_LOG",
        )

        @JvmStatic
        fun main(args: Array<String>) {
            val packageName = args.getOrNull(0)?.takeIf { it.isNotBlank() } ?: DEFAULT_PACKAGE
            val userId = args.getOrNull(1)?.toIntOrNull() ?: 0
            val permissions = if (args.size > 2) {
                args.drop(2).filter { it.isNotBlank() }
            } else {
                DEFAULT_PERMISSIONS
            }

            val service = resolvePermissionService()
            if (service == null) {
                System.err.println("PrivilegedPermissionHelper: unable to obtain IPermissionManager/IPackageManager")
                exitProcess(1)
            }

            var allOk = true
            for (perm in permissions) {
                val ok = allowlistPermission(service, packageName, perm, userId)
                println("allowlist $packageName $perm (user=$userId) -> $ok")
                if (!ok) {
                    allOk = false
                }
            }
            exitProcess(if (allOk) 0 else 2)
        }

        private fun resolvePermissionService(): Any? {
            val sm = Class.forName("android.os.ServiceManager")
            val getService = sm.getMethod("getService", String::class.java)

            // Android 11+ (API 30+): IPermissionManager on "permissionmgr"
            runCatching {
                val binder = getService.invoke(null, "permissionmgr") as? IBinder
                if (binder != null) {
                    val stub = Class.forName("android.permission.IPermissionManager\$Stub")
                    return stub.getMethod("asInterface", IBinder::class.java).invoke(null, binder)
                }
            }

            // Android 10 (API 29): IPackageManager on "package"
            runCatching {
                val binder = getService.invoke(null, "package") as? IBinder
                if (binder != null) {
                    val stub = Class.forName("android.content.pm.IPackageManager\$Stub")
                    return stub.getMethod("asInterface", IBinder::class.java).invoke(null, binder)
                }
            }

            return null
        }

        private fun allowlistPermission(
            service: Any,
            packageName: String,
            permission: String,
            userId: Int,
        ): Boolean {
            val methodNames = listOf(
                "addAllowlistedRestrictedPermission",
                "addWhitelistedRestrictedPermission",
            )
            val candidateMethods = service.javaClass.methods.filter { it.name in methodNames }
            val flagsToTry = intArrayOf(
                FLAG_PERMISSION_WHITELIST_SYSTEM,
                FLAG_PERMISSION_WHITELIST_INSTALLER,
            )

            for (method in candidateMethods) {
                val params = method.parameterTypes
                if (params.size == 4 &&
                    params[0] == String::class.java &&
                    params[1] == String::class.java &&
                    params[2] == Int::class.javaPrimitiveType &&
                    params[3] == Int::class.javaPrimitiveType
                ) {
                    for (flag in flagsToTry) {
                        val result = runCatching {
                            method.invoke(service, packageName, permission, flag, userId)
                        }.onFailure { err ->
                            val cause = err.cause ?: err
                            System.err.println(
                                "PrivilegedPermissionHelper: ${method.name}(flag=$flag) failed for $permission: ${cause.message}",
                            )
                        }.getOrNull()
                        if (result == true) {
                            return true
                        }
                    }
                }
            }
            return false
        }
    }
}
