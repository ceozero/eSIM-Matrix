package io.github.hg552.esimmatrix

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import android.util.Log
import java.util.concurrent.ConcurrentHashMap

/**
 * Receives `PackageInstaller.Session.commit(...)` callbacks for privileged
 * silent self-updates (`android.permission.INSTALL_PACKAGES`).
 *
 * - On failure or `STATUS_PENDING_USER_ACTION`, the broadcast arrives in the
 *   still-running old process and resolves the pending callback immediately.
 * - On `STATUS_SUCCESS`, Android replaces and restarts our package and delivers
 *   this broadcast to the new process, where we ensure the `:8787` gateway
 *   service recovers (alongside `GatewayBootReceiver`'s `MY_PACKAGE_REPLACED`)
 *   and optionally relaunch `MainActivity` if the update started from app UI.
 */
class AppUpdateInstallReceiver : BroadcastReceiver() {

    data class InstallCallbackResult(
        val status: Int,
        val statusMessage: String?,
        val confirmIntent: Intent?,
    )

    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action != ACTION_INSTALL_STATUS) return
        val sessionId = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        val statusMessage = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
        val confirmIntent = extractConfirmIntent(intent)

        Log.i(TAG, "PackageInstaller status=$status sessionId=$sessionId msg=${statusMessage ?: ""}")

        if (sessionId >= 0) {
            pendingCallbacks.remove(sessionId)?.invoke(
                InstallCallbackResult(
                    status = status,
                    statusMessage = statusMessage,
                    confirmIntent = confirmIntent,
                ),
            )
        }

        if (status == PackageInstaller.STATUS_SUCCESS) {
            recoverGatewayIfEnabled(context)
            if (consumePendingRelaunch(context)) {
                runCatching {
                    val launch =
                        Intent(context, MainActivity::class.java).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                        }
                    context.startActivity(launch)
                }.onFailure {
                    Log.w(TAG, "Failed to relaunch MainActivity after privileged self-update", it)
                }
            }
        }
    }

    private fun recoverGatewayIfEnabled(context: Context) {
        if (BuildConfig.FLAVOR !in setOf("m", "privileged")) return
        val shouldStart =
            runCatching {
                val gateway = SmsRelayStore.loadGateway(context)
                val sms = SmsRelayStore.load(context)
                gateway.enabled ||
                    sms.enabled ||
                    sms.barkEnabled ||
                    (!sms.telegramToken.isNullOrBlank() && !sms.telegramChatId.isNullOrBlank())
            }.getOrDefault(true)
        if (shouldStart) {
            runCatching {
                RemoteGatewayForegroundService.start(
                    context,
                    RemoteGatewayForegroundService.ACTION_RECOVER,
                )
            }.onFailure {
                Log.w(TAG, "Failed to trigger gateway recovery after privileged self-update", it)
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun extractConfirmIntent(intent: Intent): Intent? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
        } else {
            intent.getParcelableExtra(Intent.EXTRA_INTENT)
        }

    companion object {
        private const val TAG = "AppUpdateInstallRcvr"
        const val ACTION_INSTALL_STATUS =
            "io.github.hg552.esimmatrix.action.SELF_UPDATE_INSTALL_STATUS"
        private const val PREFS_NAME = "esim_matrix_self_update_prefs"
        private const val KEY_RELAUNCH_UNTIL_MS = "relaunch_activity_until_ms"
        private const val RELAUNCH_WINDOW_MS = 90_000L

        private val pendingCallbacks =
            ConcurrentHashMap<Int, (InstallCallbackResult) -> Unit>()

        fun registerCallback(sessionId: Int, callback: (InstallCallbackResult) -> Unit) {
            pendingCallbacks[sessionId] = callback
        }

        fun unregisterCallback(sessionId: Int) {
            pendingCallbacks.remove(sessionId)
        }

        fun markPendingRelaunch(context: Context) {
            runCatching {
                val until = System.currentTimeMillis() + RELAUNCH_WINDOW_MS
                context
                    .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .edit()
                    .putLong(KEY_RELAUNCH_UNTIL_MS, until)
                    .commit()
            }
        }

        fun clearPendingRelaunch(context: Context) {
            runCatching {
                context
                    .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .edit()
                    .remove(KEY_RELAUNCH_UNTIL_MS)
                    .commit()
            }
        }

        fun consumePendingRelaunch(context: Context): Boolean =
            runCatching {
                val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val until = prefs.getLong(KEY_RELAUNCH_UNTIL_MS, 0L)
                if (until <= 0L) return@runCatching false
                prefs.edit().remove(KEY_RELAUNCH_UNTIL_MS).commit()
                System.currentTimeMillis() <= until
            }.getOrDefault(false)
    }
}
