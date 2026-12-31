package io.github.hg552.esimmatrix

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.util.concurrent.Executors
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

class SmsRelayPlugin :
    FlutterPlugin,
    ActivityAware,
    MethodChannel.MethodCallHandler {
    companion object {
        private const val TAG = "SmsRelayPlugin"
        private const val CHANNEL = "ee.nekoko.sms_relay"
        private const val REQUEST_SMS_PERMISSION = 8421
        private val networkExecutor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "sms-relay-network").apply { isDaemon = true }
        }
        private val smsSendExecutor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "sms-relay-outbound").apply { isDaemon = true }
        }
        private val barkExecutor = java.util.concurrent.ThreadPoolExecutor(
            1,
            2,
            30L,
            java.util.concurrent.TimeUnit.SECONDS,
            java.util.concurrent.LinkedBlockingQueue(64),
            java.util.concurrent.ThreadPoolExecutor.AbortPolicy(),
        )

        /** Only one resend sweep may be outstanding at a time. */
        private val retryInFlight = java.util.concurrent.atomic.AtomicBoolean(false)
    }

    private var appContext: Context? = null
    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var methodChannel: MethodChannel? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingPermissionTarget: String = Manifest.permission.RECEIVE_SMS

    private val permissionResultListener =
        object : PluginRegistry.RequestPermissionsResultListener {
            override fun onRequestPermissionsResult(
                requestCode: Int,
                permissions: Array<out String>,
                grantResults: IntArray,
            ): Boolean {
                if (requestCode != REQUEST_SMS_PERMISSION) return false
                val targetPerm = pendingPermissionTarget
                val idx = permissions.indexOf(targetPerm)
                val granted = if (idx >= 0 && idx < grantResults.size) {
                    grantResults[idx] == PackageManager.PERMISSION_GRANTED
                } else {
                    grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
                }
                pendingPermissionTarget = Manifest.permission.RECEIVE_SMS
                pendingPermissionResult?.success(granted)
                pendingPermissionResult = null
                return true
            }
        }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        methodChannel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isAvailable" -> result.success(isAvailable())
            "hasPermission" -> result.success(hasSmsPermission())
            "hasSendSmsPermission" -> result.success(hasSendSmsPermission())
            "hasCallPermission" -> result.success(hasCallPermission())
            "requestPermission" -> requestPermission(call, result)
            "sendSms" -> sendSms(call, result)
            "loadConfiguration" -> loadConfiguration(result)
            "saveConfiguration" -> saveConfiguration(call, result)
            "saveBarkConfiguration" -> saveBarkConfiguration(call, result)
            "testBark" -> testBark(result)
            "clearBarkConfiguration" -> clearBarkConfiguration(result)
            "sendBarkNotification" -> sendBarkNotification(call, result)
            "discoverTelegramChat" -> discoverTelegramChat(call, result)
            "testTelegram" -> testTelegram(result)
            "testWebhook" -> testWebhook(result)
            "testCfWorker" -> testCfWorker(result)
            "clearToken" -> clearToken(result)
            "isGatewayAvailable" -> result.success(isGatewayAvailable())
            "loadGatewayConfiguration" -> loadGatewayConfiguration(result)
            "saveGatewayToken" -> saveGatewayToken(call, result)
            "canScheduleExactAlarms" -> result.success(canScheduleExactAlarms())
            "requestExactAlarmPermission" -> requestExactAlarmPermission(result)
            "startGateway" -> startGateway(result)
            "stopGateway" -> stopGateway(result)
            "scheduleGatewayRevert" -> scheduleGatewayRevert(call, result)
            "cancelGatewayRevert" -> cancelGatewayRevert(result)
            "clearGatewayToken" -> clearGatewayToken(result)
            "loadHistory" -> loadHistory(result)
            "deleteHistoryItem" -> deleteHistoryItem(call, result)
            "clearHistory" -> clearHistory(result)
            "retryFailedHistory" -> retryFailedHistory(call, result)
            "getDeviceHealth" -> getDeviceHealth(result)
            else -> result.notImplemented()
        }
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        attachActivity(binding)
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        attachActivity(binding)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        detachActivity()
    }

    override fun onDetachedFromActivity() {
        detachActivity()
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        detachActivity()
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        appContext = null
    }

    private fun attachActivity(binding: ActivityPluginBinding) {
        detachActivity()
        activity = binding.activity
        activityBinding = binding
        binding.addRequestPermissionsResultListener(permissionResultListener)
    }

    private fun detachActivity() {
        activityBinding?.removeRequestPermissionsResultListener(permissionResultListener)
        activityBinding = null
        activity = null
        pendingPermissionResult?.error("activity_unavailable", "Activity was detached", null)
        pendingPermissionResult = null
    }

    private fun isAvailable(): Boolean {
        val context = appContext ?: return false
        return BuildConfig.FLAVOR in setOf("nexus", "m", "privileged") &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            context.packageManager.hasSystemFeature(PackageManager.FEATURE_TELEPHONY)
    }

    private fun isGatewayAvailable(): Boolean {
        val context = appContext ?: return false
        return BuildConfig.FLAVOR in setOf("m", "privileged") &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            context.packageManager.hasSystemFeature(PackageManager.FEATURE_TELEPHONY)
    }


    private fun hasSmsPermission(): Boolean {
        val context = appContext ?: return false
        return isAvailable() &&
            context.checkSelfPermission(Manifest.permission.RECEIVE_SMS) ==
                PackageManager.PERMISSION_GRANTED
    }

    private fun hasCallPermission(): Boolean {
        val context = appContext ?: return false
        return isGatewayAvailable() &&
            context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) ==
                PackageManager.PERMISSION_GRANTED
    }

    private fun hasSendSmsPermission(): Boolean {
        val context = appContext ?: return false
        return isGatewayAvailable() &&
            context.checkSelfPermission(Manifest.permission.SEND_SMS) ==
                PackageManager.PERMISSION_GRANTED
    }

    private fun requestPermission(call: MethodCall, result: MethodChannel.Result) {
        if (!isAvailable()) {
            result.error("unsupported", "SMS relay is not included in this app variant", null)
            return
        }
        val requireCall = call.argument<Boolean>("requireCall") == true
        val requireSendSms = call.argument<Boolean>("requireSendSms") == true
        val requireSms = call.argument<Boolean>("requireSms") ?: (!requireCall && !requireSendSms)
        val alreadySatisfied = (!requireSms || hasSmsPermission()) &&
            (!requireCall || hasCallPermission()) &&
            (!requireSendSms || hasSendSmsPermission())
        if (alreadySatisfied) {
            result.success(true)
            return
        }
        val currentActivity = activity
        if (currentActivity == null) {
            result.error("activity_unavailable", "Permission request needs a foreground activity", null)
            return
        }
        if (pendingPermissionResult != null) {
            result.error("permission_request_pending", "A permission request is already active", null)
            return
        }
        pendingPermissionTarget = when {
            requireSendSms && !requireSms -> Manifest.permission.SEND_SMS
            requireCall && !requireSms -> Manifest.permission.READ_PHONE_STATE
            else -> Manifest.permission.RECEIVE_SMS
        }
        pendingPermissionResult = result
        val perms = mutableListOf(
            Manifest.permission.RECEIVE_SMS,
            Manifest.permission.READ_SMS,
        )
        if (isGatewayAvailable()) {
            perms.add(Manifest.permission.SEND_SMS)
            perms.add(Manifest.permission.READ_PHONE_STATE)
            perms.add(Manifest.permission.READ_CALL_LOG)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            perms.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        currentActivity.requestPermissions(
            perms.toTypedArray(),
            REQUEST_SMS_PERMISSION,
        )
    }

    @android.annotation.SuppressLint("MissingPermission")
    private fun sendSms(call: MethodCall, result: MethodChannel.Result) {
        if (!isGatewayAvailable()) {
            result.error("unsupported", "Outbound SMS is not included in this app variant", null)
            return
        }
        val context = appContext ?: run {
            result.error("unavailable", "SMS relay is not ready", null)
            return
        }
        if (!hasSendSmsPermission()) {
            result.error("send_sms_permission_required", "SEND_SMS permission is not granted", null)
            return
        }
        val rawTo = call.argument<String>("to")?.trim().orEmpty()
        val normalizedTo = rawTo.replace(Regex("[\\s()\\-]+"), "")
        if (!normalizedTo.matches(Regex("^\\+?[0-9]{3,24}$"))) {
            result.error("invalid_recipient", "Invalid recipient phone number", null)
            return
        }
        val text = call.argument<String>("text")?.trim().orEmpty()
        if (text.isEmpty() || text.length > 500) {
            result.error("invalid_sms_body", "SMS text must be 1..500 characters", null)
            return
        }
        val requestedSubId = call.argument<Number>("subscriptionId")?.toInt()
        val requestedSlotIndex = call.argument<Number>("slotIndex")?.toInt()

        var resolvedSubId = android.telephony.SubscriptionManager.INVALID_SUBSCRIPTION_ID
        var resolvedSlotIndex: Int? = null
        var resolvedCarrier: String? = null

        val activeSubs = if (hasCallPermission()) {
            runCatching {
                context.getSystemService(android.telephony.SubscriptionManager::class.java)
                    ?.activeSubscriptionInfoList
                    .orEmpty()
            }.getOrDefault(emptyList())
        } else {
            emptyList()
        }

        when {
            requestedSubId != null && requestedSubId >= 0 -> {
                val match = activeSubs.firstOrNull { it.subscriptionId == requestedSubId }
                resolvedSubId = requestedSubId
                resolvedSlotIndex = match?.simSlotIndex
                resolvedCarrier = match?.carrierName?.toString()?.takeIf(String::isNotBlank)
            }
            requestedSlotIndex != null && requestedSlotIndex >= 0 -> {
                if (activeSubs.isNotEmpty()) {
                    val match = activeSubs.firstOrNull { it.simSlotIndex == requestedSlotIndex }
                    if (match == null) {
                        result.error(
                            "subscription_not_ready",
                            "No active SIM subscription on slot ${requestedSlotIndex + 1}",
                            null,
                        )
                        return
                    }
                    resolvedSubId = match.subscriptionId
                    resolvedSlotIndex = match.simSlotIndex
                    resolvedCarrier = match.carrierName?.toString()?.takeIf(String::isNotBlank)
                }
            }
        }
        if (resolvedSubId == android.telephony.SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
            val single = if (activeSubs.size == 1) activeSubs.single() else null
            if (single != null) {
                resolvedSubId = single.subscriptionId
                resolvedSlotIndex = single.simSlotIndex
                resolvedCarrier = single.carrierName?.toString()?.takeIf(String::isNotBlank)
            } else {
                val defSub = android.telephony.SmsManager.getDefaultSmsSubscriptionId()
                if (defSub != android.telephony.SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
                    val match = activeSubs.firstOrNull { it.subscriptionId == defSub }
                    resolvedSubId = defSub
                    resolvedSlotIndex = match?.simSlotIndex
                    resolvedCarrier = match?.carrierName?.toString()?.takeIf(String::isNotBlank)
                } else if (activeSubs.isNotEmpty()) {
                    val first = activeSubs.first()
                    resolvedSubId = first.subscriptionId
                    resolvedSlotIndex = first.simSlotIndex
                    resolvedCarrier = first.carrierName?.toString()?.takeIf(String::isNotBlank)
                }
            }
        }
        if (resolvedSubId == android.telephony.SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
            result.error("subscription_not_found", "No active SIM subscription available to send SMS", null)
            return
        }

        @Suppress("DEPRECATION")
        val smsManager = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            context.getSystemService(android.telephony.SmsManager::class.java)
                ?.createForSubscriptionId(resolvedSubId)
                ?: android.telephony.SmsManager.getSmsManagerForSubscriptionId(resolvedSubId)
        } else {
            android.telephony.SmsManager.getSmsManagerForSubscriptionId(resolvedSubId)
        }
        if (smsManager == null) {
            result.error("sms_manager_unavailable", "SmsManager is unavailable", null)
            return
        }

        try {
            smsSendExecutor.execute {
                val parts = runCatching { smsManager.divideMessage(text) }
                    .getOrNull()
                    ?.takeIf { it.isNotEmpty() }
                    ?: arrayListOf(text)
                val action = "io.github.hg552.esimmatrix.SMS_SENT.${java.util.UUID.randomUUID()}"
                val latch = java.util.concurrent.CountDownLatch(parts.size)
                val firstError = java.util.concurrent.atomic.AtomicReference<String?>(null)
                val seenParts = java.util.Collections.synchronizedSet(mutableSetOf<Int>())

                val receiver = object : android.content.BroadcastReceiver() {
                    override fun onReceive(ctx: Context?, intent: Intent?) {
                        val idx = intent?.getIntExtra("part", 0) ?: 0
                        if (!seenParts.add(idx)) return
                        if (resultCode != Activity.RESULT_OK) {
                            val code = when (resultCode) {
                                android.telephony.SmsManager.RESULT_ERROR_NO_SERVICE -> "sms_no_service"
                                android.telephony.SmsManager.RESULT_ERROR_RADIO_OFF -> "sms_radio_off"
                                android.telephony.SmsManager.RESULT_ERROR_LIMIT_EXCEEDED -> "sms_limit_exceeded"
                                android.telephony.SmsManager.RESULT_ERROR_FDN_CHECK_FAILURE,
                                android.telephony.SmsManager.RESULT_ERROR_SHORT_CODE_NOT_ALLOWED,
                                android.telephony.SmsManager.RESULT_ERROR_SHORT_CODE_NEVER_ALLOWED,
                                -> "sms_blocked"
                                else -> "sms_send_failed_$resultCode"
                            }
                            firstError.compareAndSet(null, code)
                        }
                        latch.countDown()
                    }
                }

                val filter = android.content.IntentFilter(action)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
                } else {
                    @Suppress("UnspecifiedRegisterReceiverFlag")
                    context.registerReceiver(receiver, filter)
                }

                try {
                    val sentIntents = ArrayList<android.app.PendingIntent>(parts.size)
                    for (i in parts.indices) {
                        val sentIntent = android.content.Intent(action)
                            .setPackage(context.packageName)
                            .putExtra("part", i)
                        val pi = android.app.PendingIntent.getBroadcast(
                            context,
                            i,
                            sentIntent,
                            android.app.PendingIntent.FLAG_IMMUTABLE or
                                android.app.PendingIntent.FLAG_UPDATE_CURRENT,
                        )
                        sentIntents.add(pi)
                    }
                    if (parts.size == 1) {
                        smsManager.sendTextMessage(
                            normalizedTo,
                            null,
                            parts[0],
                            sentIntents[0],
                            null,
                        )
                    } else {
                        smsManager.sendMultipartTextMessage(
                            normalizedTo,
                            null,
                            parts,
                            sentIntents,
                            null,
                        )
                    }
                    val finished = latch.await(28L, java.util.concurrent.TimeUnit.SECONDS)
                    val errCode = firstError.get()
                    Handler(Looper.getMainLooper()).post {
                        when {
                            !finished -> result.error(
                                "sms_send_timeout",
                                "Timed out waiting for cellular SMS center acknowledgement",
                                null,
                            )
                            errCode != null -> result.error(
                                errCode,
                                "Cellular network rejected outbound SMS ($errCode)",
                                null,
                            )
                            else -> result.success(
                                mapOf(
                                    "sent" to true,
                                    "to" to normalizedTo,
                                    "subscriptionId" to resolvedSubId,
                                    "slotIndex" to resolvedSlotIndex,
                                    "carrierName" to resolvedCarrier,
                                    "parts" to parts.size,
                                ),
                            )
                        }
                    }
                } catch (e: SecurityException) {
                    Handler(Looper.getMainLooper()).post {
                        result.error("send_sms_permission_required", e.message, null)
                    }
                } catch (e: Exception) {
                    Handler(Looper.getMainLooper()).post {
                        result.error("sms_dispatch_failed", e.message, null)
                    }
                } finally {
                    runCatching { context.unregisterReceiver(receiver) }
                }
            }
        } catch (_: Exception) {
            result.error("queue_unavailable", "SMS request could not be queued", null)
        }
    }

    private fun loadConfiguration(result: MethodChannel.Result) {
        if (!isAvailable()) {
            result.error("unsupported", "SMS relay is not included in this app variant", null)
            return
        }
        try {
            val settings = SmsRelayStore.load(appContext!!)
            result.success(
                mapOf(
                    "mode" to settings.mode,
                    "enabled" to settings.enabled,
                    "endpoint" to settings.endpoint,
                    "webhookEndpoint" to settings.webhookEndpoint,
                    "telegramChatId" to settings.telegramChatId,
                    "cfChannelId" to settings.cfChannelId,
                    "cfTokenConfigured" to !settings.cfToken.isNullOrBlank(),
                    "tokenConfigured" to !settings.token.isNullOrBlank(),
                    "webhookTokenConfigured" to !settings.webhookToken.isNullOrBlank(),
                    "telegramTokenConfigured" to !settings.telegramToken.isNullOrBlank(),
                    "lastDeliveryAtMillis" to settings.lastDeliveryAtMillis,
                    "lastDeliveryError" to settings.lastDeliveryError,
                    "barkEnabled" to settings.barkEnabled,
                    "barkServerUrl" to (settings.barkServerUrl ?: BarkPushClient.DEFAULT_SERVER_URL),
                    "barkKeyConfigured" to !settings.barkDeviceKey.isNullOrBlank(),
                    "barkGroup" to (settings.barkGroup ?: BarkPushClient.DEFAULT_GROUP),
                    "barkPushSms" to settings.barkPushSms,
                    "barkPushCalls" to settings.barkPushCalls,
                    "barkPushSwitch" to settings.barkPushSwitch,
                    "barkPushBattery" to settings.barkPushBattery,
                    "barkLastDeliveryAtMillis" to settings.barkLastDeliveryAtMillis,
                    "barkLastDeliveryError" to settings.barkLastDeliveryError,
                    "gatewayAvailable" to isGatewayAvailable(),
                    "hasSmsPermission" to hasSmsPermission(),
                    "hasSendSmsPermission" to hasSendSmsPermission(),
                    "hasCallPermission" to hasCallPermission(),
                ),
            )
        } catch (_: Exception) {
            result.error("settings_unavailable", "SMS relay settings could not be read", null)
        }
    }

    private fun saveConfiguration(call: MethodCall, result: MethodChannel.Result) {
        if (!isAvailable()) {
            result.error("unsupported", "SMS relay is not included in this app variant", null)
            return
        }
        val mode = call.argument<String>("mode") ?: SmsRelayMode.WEBHOOK
        val endpoint = call.argument<String>("endpoint")
        val telegramChatId = call.argument<String>("telegramChatId")
        val cfChannelId = call.argument<String>("cfChannelId")
        val token = call.argument<String>("token")
        val enabled = call.argument<Boolean>("enabled") ?: false
        try {
            SmsRelayStore.save(appContext!!, mode, endpoint, telegramChatId, cfChannelId, token, enabled)
            if (isGatewayAvailable()) {
                syncForegroundServiceState(appContext!!)
            }
            result.success(null)
        } catch (error: IllegalArgumentException) {
            val code = error.message?.takeIf {
                it in setOf(
                    "invalid_endpoint",
                    "https_required",
                    "invalid_mode",
                    "invalid_chat_id",
                    "invalid_channel_id",
                    "invalid_cf_secret",
                    "token_required",
                    "token_too_large",
                )
            } ?: "invalid_config"
            result.error(code, code, null)
        } catch (_: Exception) {
            result.error("storage_error", "SMS relay settings could not be saved", null)
        }
    }

    private fun syncForegroundServiceState(context: Context) {
        val updatedSms = SmsRelayStore.load(context)
        val hasTelegramControl = !updatedSms.telegramToken.isNullOrBlank() &&
            !updatedSms.telegramChatId.isNullOrBlank()
        val hasWebhookControl = !updatedSms.webhookEndpoint.isNullOrBlank() &&
            !updatedSms.webhookToken.isNullOrBlank()
        val shouldRun = updatedSms.enabled ||
            updatedSms.barkEnabled ||
            hasTelegramControl ||
            hasWebhookControl ||
            SmsRelayStore.loadGateway(context).enabled
        if (shouldRun) {
            RemoteGatewayForegroundService.start(context)
        } else {
            RemoteGatewayForegroundService.stop(context)
        }
    }

    private fun saveBarkConfiguration(call: MethodCall, result: MethodChannel.Result) {
        if (!isAvailable()) {
            result.error("unsupported", "SMS relay is not included in this app variant", null)
            return
        }
        val enabled = call.argument<Boolean>("enabled") ?: false
        val serverUrl = call.argument<String>("serverUrl")
        val deviceKey = call.argument<String>("deviceKey")
        val fullUrl = call.argument<String>("fullUrl")
        val group = call.argument<String>("group")
        val pushSms = call.argument<Boolean>("pushSms") ?: true
        val pushCalls = call.argument<Boolean>("pushCalls") ?: true
        val pushSwitch = call.argument<Boolean>("pushSwitch") ?: true
        val pushBattery = call.argument<Boolean>("pushBattery") ?: true
        try {
            SmsRelayStore.saveBark(
                context = appContext!!,
                enabled = enabled,
                rawServerUrl = serverUrl,
                rawDeviceKey = deviceKey,
                rawFullUrl = fullUrl,
                rawGroup = group,
                pushSms = pushSms,
                pushCalls = pushCalls,
                pushSwitch = pushSwitch,
                pushBattery = pushBattery,
            )
            if (isGatewayAvailable()) {
                syncForegroundServiceState(appContext!!)
            }
            result.success(null)
        } catch (error: IllegalArgumentException) {
            val code = error.message?.takeIf {
                it in setOf(
                    "invalid_endpoint",
                    "https_required",
                    "invalid_bark_key",
                    "bark_key_required",
                    "bark_input_conflict",
                    "token_too_large",
                )
            } ?: "invalid_config"
            result.error(code, code, null)
        } catch (_: Exception) {
            result.error("storage_error", "Bark settings could not be saved", null)
        }
    }

    private fun testBark(result: MethodChannel.Result) {
        if (!isAvailable()) {
            result.error("unsupported", "SMS relay is not included in this app variant", null)
            return
        }
        val context = appContext ?: run {
            result.error("unavailable", "SMS relay is not ready", null)
            return
        }
        val settings = try {
            SmsRelayStore.load(context)
        } catch (_: Exception) {
            result.error("settings_unavailable", "SMS relay settings could not be read", null)
            return
        }
        if (!settings.hasBarkCredentials) {
            result.error("bark_config_required", "Save a Bark server URL and Device Key first", null)
            return
        }
        val expectedGen = settings.barkConfigGeneration
        try {
            barkExecutor.execute {
                val live = runCatching { SmsRelayStore.load(context) }.getOrNull()
                if (live == null || !live.hasBarkCredentials || live.barkConfigGeneration != expectedGen) {
                    Handler(Looper.getMainLooper()).post {
                        result.error("bark_config_changed", "Bark configuration changed before test ran", null)
                    }
                    return@execute
                }
                val err = BarkPushClient.sendTestMessage(live.barkServerUrl!!, live.barkDeviceKey!!, live.barkGroup)
                SmsRelayStore.recordBarkDelivery(context, err == null, err, expectedGeneration = expectedGen)
                if (err == null) {
                    SmsRelayStore.recordDelivery(
                        context,
                        delivered = true,
                        sender = "eSIM-Matrix Bark 测试",
                        body = "这是一条来自 eSIM-Matrix 的 Bark 推送连通性测试消息（示例验证码：888666）。",
                        mode = SmsRelayMode.BARK,
                    )
                    Handler(Looper.getMainLooper()).post { result.success(true) }
                } else {
                    Handler(Looper.getMainLooper()).post { result.error(err, err, null) }
                }
            }
        } catch (_: Exception) {
            result.error("queue_unavailable", "Request could not be queued", null)
        }
    }

    private fun clearBarkConfiguration(result: MethodChannel.Result) {
        if (!isAvailable()) {
            result.error("unsupported", "SMS relay is not included in this app variant", null)
            return
        }
        try {
            SmsRelayStore.clearBark(appContext!!)
            if (isGatewayAvailable()) {
                syncForegroundServiceState(appContext!!)
            }
            result.success(null)
        } catch (_: Exception) {
            result.error("storage_error", "Bark settings could not be cleared", null)
        }
    }

    private fun sendBarkNotification(call: MethodCall, result: MethodChannel.Result) {
        if (!isAvailable()) {
            result.success(false)
            return
        }
        val context = appContext ?: run {
            result.success(false)
            return
        }
        val settings = runCatching { SmsRelayStore.load(context) }.getOrNull() ?: run {
            result.success(false)
            return
        }
        if (!settings.barkEnabled || !settings.hasBarkCredentials) {
            result.success(false)
            return
        }
        val category = call.argument<String>("category")?.trim()?.lowercase().orEmpty()
        fun isCategoryAllowed(cfg: SmsRelaySettings): Boolean = when (category) {
            "sms" -> cfg.barkPushSms
            "call" -> cfg.barkPushCalls
            "switch" -> cfg.barkPushSwitch
            "battery" -> cfg.barkPushBattery
            else -> true
        }
        if (!isCategoryAllowed(settings)) {
            result.success(false)
            return
        }
        val title = call.argument<String>("title")?.trim().orEmpty()
        val body = call.argument<String>("body")?.trim().orEmpty()
        if (title.isEmpty() && body.isEmpty()) {
            result.success(false)
            return
        }
        val subtitle = call.argument<String>("subtitle")
        val explicitGroup = call.argument<String>("group")?.trim().takeIf { !it.isNullOrEmpty() }
        val level = call.argument<String>("level") ?: "active"
        val copy = call.argument<String>("copy")
        val autoCopy = call.argument<Boolean>("autoCopy") ?: false
        val isCall = call.argument<Boolean>("call") ?: false
        val expectedGen = settings.barkConfigGeneration

        try {
            barkExecutor.execute {
                val live = runCatching { SmsRelayStore.load(context) }.getOrNull()
                if (live == null || !live.barkEnabled || !live.hasBarkCredentials ||
                    !isCategoryAllowed(live) || live.barkConfigGeneration != expectedGen
                ) {
                    Handler(Looper.getMainLooper()).post { result.success(false) }
                    return@execute
                }
                val baseGroup = BarkPushClient.normalizeGroup(live.barkGroup)
                val groupSuffix = explicitGroup
                    ?: when (category) {
                        "sms" -> "短信"
                        "call" -> "来电"
                        "switch" -> "切卡"
                        "battery" -> "设备告警"
                        else -> null
                    }
                val fullGroup = if (groupSuffix != null) "$baseGroup · $groupSuffix" else baseGroup
                val err = BarkPushClient.sendNotification(
                    serverUrl = live.barkServerUrl!!,
                    deviceKey = live.barkDeviceKey!!,
                    group = fullGroup,
                    title = title,
                    body = body,
                    subtitle = subtitle,
                    level = level,
                    copy = copy,
                    autoCopy = autoCopy,
                    call = isCall,
                )
                SmsRelayStore.recordBarkDelivery(context, err == null, err, expectedGeneration = expectedGen)
                Handler(Looper.getMainLooper()).post { result.success(err == null) }
            }
        } catch (_: Exception) {
            result.success(false)
        }
    }

    private fun discoverTelegramChat(call: MethodCall, result: MethodChannel.Result) {
        if (!isAvailable()) {
            result.error("unsupported", "SMS relay is not included in this app variant", null)
            return
        }
        val context = appContext ?: run {
            result.error("unavailable", "SMS relay is not ready", null)
            return
        }
        val token = try {
            call.argument<String>("token")?.trim()?.takeIf(String::isNotEmpty)
                ?: SmsRelayStore.load(context).telegramToken
        } catch (_: Exception) {
            result.error("settings_unavailable", "SMS relay settings could not be read", null)
            return
        }
        if (token.isNullOrBlank()) {
            result.error("token_required", "Enter a Telegram bot token first", null)
            return
        }

        try {
            networkExecutor.execute {
                try {
                    val chat = TelegramBotClient.discoverPrivateChat(token)
                    Handler(Looper.getMainLooper()).post {
                        result.success(mapOf("chatId" to chat.chatId, "displayName" to chat.displayName))
                    }
                } catch (error: TelegramBotException) {
                    Handler(Looper.getMainLooper()).post {
                        result.error(error.errorCode, error.errorCode, null)
                    }
                } catch (_: Exception) {
                    Handler(Looper.getMainLooper()).post {
                        result.error("telegram_network_error", "Telegram request failed", null)
                    }
                }
            }
        } catch (_: Exception) {
            result.error("telegram_unavailable", "Telegram request could not be queued", null)
        }
    }

    private fun loadGatewayConfiguration(result: MethodChannel.Result) {
        if (!isGatewayAvailable()) {
            result.error("unsupported", "Remote control is not included in this app variant", null)
            return
        }
        try {
            val gateway = SmsRelayStore.loadGateway(appContext!!)
            val sms = SmsRelayStore.load(appContext!!)
            result.success(
                mapOf(
                    "enabled" to gateway.enabled,
                    "apiToken" to gateway.apiToken,
                    "telegramToken" to sms.telegramToken,
                    "telegramChatId" to sms.telegramChatId,
                    "webhookEndpoint" to sms.webhookEndpoint,
                    "webhookToken" to sms.webhookToken,
                    "barkEnabled" to sms.barkEnabled,
                    "barkServerUrl" to (sms.barkServerUrl ?: BarkPushClient.DEFAULT_SERVER_URL),
                    "barkKeyConfigured" to !sms.barkDeviceKey.isNullOrBlank(),
                    "barkGroup" to (sms.barkGroup ?: BarkPushClient.DEFAULT_GROUP),
                    "barkPushSms" to sms.barkPushSms,
                    "barkPushCalls" to sms.barkPushCalls,
                    "barkPushSwitch" to sms.barkPushSwitch,
                    "barkPushBattery" to sms.barkPushBattery,
                    "barkLastDeliveryAtMillis" to sms.barkLastDeliveryAtMillis,
                    "barkLastDeliveryError" to sms.barkLastDeliveryError,
                    "canScheduleExactAlarms" to canScheduleExactAlarms(),
                ),
            )
        } catch (_: Exception) {
            result.error("settings_unavailable", "Gateway settings could not be read", null)
        }
    }

    private fun saveGatewayToken(call: MethodCall, result: MethodChannel.Result) {
        if (!isGatewayAvailable()) {
            result.error("unsupported", "Remote control is not included in this app variant", null)
            return
        }
        val token = call.argument<String>("token")
        if (token.isNullOrBlank()) {
            result.error("token_required", "Generate an API token before saving", null)
            return
        }
        try {
            SmsRelayStore.saveGatewayToken(appContext!!, token)
            result.success(null)
        } catch (error: IllegalArgumentException) {
            result.error(error.message ?: "invalid_api_token", "API token is invalid", null)
        } catch (_: Exception) {
            result.error("storage_error", "API token could not be saved", null)
        }
    }

    private fun canScheduleExactAlarms(): Boolean {
        val context = appContext ?: return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        val manager = context.getSystemService(android.app.AlarmManager::class.java) ?: return false
        return manager.canScheduleExactAlarms()
    }

    private fun requestExactAlarmPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S || canScheduleExactAlarms()) {
            result.success(canScheduleExactAlarms())
            return
        }
        val context = appContext
        val currentActivity = activity
        if (context == null || currentActivity == null) {
            result.error("activity_unavailable", "Exact-alarm access needs a foreground activity", null)
            return
        }
        try {
            currentActivity.startActivity(
                android.content.Intent(
                    android.provider.Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                    android.net.Uri.parse("package:${context.packageName}"),
                ),
            )
            result.success(false)
        } catch (_: Exception) {
            result.error("exact_alarm_unavailable", "Open app alarm access in system settings", null)
        }
    }

    private fun startGateway(result: MethodChannel.Result) {
        if (!isGatewayAvailable()) {
            result.error("unsupported", "Remote control is not included in this app variant", null)
            return
        }
        val context = appContext ?: run {
            result.error("unavailable", "Gateway is not ready", null)
            return
        }
        try {
            SmsRelayStore.setGatewayEnabled(context, true)
            RemoteGatewayForegroundService.start(context)
            result.success(null)
        } catch (error: IllegalArgumentException) {
            SmsRelayStore.setGatewayEnabled(context, false)
            result.error(error.message ?: "start_failed", "Gateway could not be started", null)
        } catch (_: Exception) {
            SmsRelayStore.setGatewayEnabled(context, false)
            result.error("start_failed", "Gateway could not be started", null)
        }
    }

    private fun stopGateway(result: MethodChannel.Result) {
        if (!isGatewayAvailable()) {
            result.error("unsupported", "Remote control is not included in this app variant", null)
            return
        }
        val context = appContext ?: run {
            result.error("unavailable", "Gateway is not ready", null)
            return
        }
        try {
            SmsRelayStore.setGatewayEnabled(context, false)
            GatewayAlarm.cancel(context)
            syncForegroundServiceState(context)
            result.success(null)
        } catch (_: Exception) {
            result.error("stop_failed", "Gateway could not be stopped", null)
        }
    }

    private fun scheduleGatewayRevert(call: MethodCall, result: MethodChannel.Result) {
        if (!isGatewayAvailable()) {
            result.error("unsupported", "Remote control is not included in this app variant", null)
            return
        }
        val deadline = call.argument<Long>("deadlineEpochMillis")
        if (deadline == null || deadline <= System.currentTimeMillis()) {
            result.error("invalid_deadline", "Revert deadline must be in the future", null)
            return
        }
        val context = appContext ?: run {
            result.error("unavailable", "Gateway is not ready", null)
            return
        }
        if (!GatewayAlarm.schedule(context, deadline)) {
            result.error("exact_alarm_required", "Exact-alarm access is required for profile fallback", null)
            return
        }
        result.success(null)
    }

    private fun cancelGatewayRevert(result: MethodChannel.Result) {
        if (!isGatewayAvailable()) {
            result.error("unsupported", "Remote control is not included in this app variant", null)
            return
        }
        GatewayAlarm.cancel(appContext!!)
        result.success(null)
    }

    private fun clearGatewayToken(result: MethodChannel.Result) {
        if (!isGatewayAvailable()) {
            result.error("unsupported", "Remote control is not included in this app variant", null)
            return
        }
        try {
            GatewayAlarm.cancel(appContext!!)
            SmsRelayStore.clearGatewayToken(appContext!!)
            syncForegroundServiceState(appContext!!)
            result.success(null)
        } catch (_: Exception) {
            result.error("storage_error", "API token could not be removed", null)
        }
    }

    private fun testTelegram(result: MethodChannel.Result) {
        if (!isAvailable()) {
            result.error("unsupported", "SMS relay is not included in this app variant", null)
            return
        }
        val settings = try {
            SmsRelayStore.load(appContext!!)
        } catch (_: Exception) {
            result.error("settings_unavailable", "SMS relay settings could not be read", null)
            return
        }
        val token = settings.telegramToken
        val chatId = settings.telegramChatId
        if (token.isNullOrBlank() || chatId.isNullOrBlank()) {
            result.error("telegram_config_required", "Save a Telegram bot token and destination Chat ID first", null)
            return
        }

        try {
            networkExecutor.execute {
                try {
                    TelegramBotClient.sendTestMessage(token, chatId)
                    SmsRelayStore.recordDelivery(
                        appContext!!,
                        delivered = true,
                        sender = "eSIM-Matrix 测试",
                        body = "这是一条来自 eSIM-Matrix 的 Telegram 转发连通性测试消息。",
                        mode = SmsRelayMode.TELEGRAM,
                    )
                    Handler(Looper.getMainLooper()).post { result.success(true) }
                } catch (error: TelegramBotException) {
                    Handler(Looper.getMainLooper()).post {
                        result.error(error.errorCode, error.errorCode, null)
                    }
                } catch (_: Exception) {
                    Handler(Looper.getMainLooper()).post {
                        result.error("telegram_network_error", "Telegram request failed", null)
                    }
                }
            }
        } catch (_: Exception) {
            result.error("telegram_unavailable", "Telegram request could not be queued", null)
        }
    }

    private fun testCfWorker(result: MethodChannel.Result) {
        if (!isAvailable()) {
            result.error("unsupported", "SMS relay is not included in this app variant", null)
            return
        }
        val settings = try {
            SmsRelayStore.load(appContext!!)
        } catch (_: Exception) {
            result.error("settings_unavailable", "SMS relay settings could not be read", null)
            return
        }
        val endpoint = settings.endpoint
        val channelId = settings.cfChannelId
        val token = settings.cfToken
        if (endpoint.isNullOrBlank() || channelId.isNullOrBlank() || token.isNullOrBlank()) {
            result.error("cf_config_required", "Save Worker endpoint, Channel ID and Secret Key first", null)
            return
        }

        try {
            networkExecutor.execute {
                try {
                    val err = SmsRelayCfWorkerClient.post(
                        endpoint,
                        channelId,
                        token,
                        "eSIM-Matrix 验证通道",
                        "【eSIM-Matrix】您正在验证 Cloudflare 加密隧道接码看板，验证码为：888666，打通即享零知识安全接码。",
                        SmsRelayOrigin(1, 0, "TestCarrier"),
                        System.currentTimeMillis(),
                    )
                    if (err == null) {
                        SmsRelayStore.recordDelivery(
                            appContext!!,
                            delivered = true,
                            sender = "eSIM-Matrix 验证通道",
                            body = "这是一条来自 eSIM-Matrix 的 CF Worker 隧道测试消息。",
                            mode = SmsRelayMode.CF_WORKER,
                        )
                        Handler(Looper.getMainLooper()).post { result.success(true) }
                    } else {
                        Handler(Looper.getMainLooper()).post { result.error(err, err, null) }
                    }
                } catch (e: Exception) {
                    Handler(Looper.getMainLooper()).post {
                        result.error("network_error", e.message, null)
                    }
                }
            }
        } catch (_: Exception) {
            result.error("queue_unavailable", "Request could not be queued", null)
        }
    }
    private fun testWebhook(result: MethodChannel.Result) {
        if (!isAvailable()) {
            result.error("unsupported", "SMS relay is not included in this app variant", null)
            return
        }
        val settings = try {
            SmsRelayStore.load(appContext!!)
        } catch (_: Exception) {
            result.error("settings_unavailable", "SMS relay settings could not be read", null)
            return
        }
        val endpoint = settings.webhookEndpoint ?: settings.endpoint
        val token = settings.webhookToken ?: settings.token
        if (endpoint.isNullOrBlank() || token.isNullOrBlank()) {
            result.error("webhook_config_required", "Save a Webhook URL and Bearer token first", null)
            return
        }
        try {
            networkExecutor.execute {
                try {
                    val payload = org.json.JSONObject()
                        .put("event", "sms.received")
                        .put("messageId", java.util.UUID.randomUUID().toString())
                        .put("sender", "eSIM-Matrix 测试")
                        .put("body", "【eSIM-Matrix】Webhook 连通性测试成功，示例验证码：654321。")
                        .put("otp", "654321")
                        .put("receivedAtEpochMillis", System.currentTimeMillis())
                        .put("slotIndex", 1)
                        .put("carrierName", "eSIM-Matrix")
                        .toString()
                    val code = SmsRelayWebhookClient.post(endpoint, token, payload)
                    if (code in 200..299) {
                        SmsRelayStore.recordDelivery(
                            appContext!!,
                            delivered = true,
                            sender = "eSIM-Matrix 测试",
                            body = "这是一条来自 eSIM-Matrix 的 Webhook 连通性测试消息。",
                            mode = SmsRelayMode.WEBHOOK,
                        )
                        Handler(Looper.getMainLooper()).post { result.success(true) }
                    } else {
                        Handler(Looper.getMainLooper()).post {
                            result.error("http_$code", "Webhook returned HTTP $code", null)
                        }
                    }
                } catch (e: Exception) {
                    Handler(Looper.getMainLooper()).post {
                        result.error("network_error", e.message, null)
                    }
                }
            }
        } catch (_: Exception) {
            result.error("queue_unavailable", "Request could not be queued", null)
        }
    }



    private fun clearToken(result: MethodChannel.Result) {
        if (!isAvailable()) {
            result.error("unsupported", "SMS relay is not included in this app variant", null)
            return
        }
        try {
            SmsRelayStore.clearToken(appContext!!)
            if (isGatewayAvailable()) {
                syncForegroundServiceState(appContext!!)
            }
            result.success(null)
        } catch (_: Exception) {
            result.error("storage_error", "Saved token could not be removed", null)
        }
    }

    private fun loadHistory(result: MethodChannel.Result) {
        val context = appContext ?: run {
            result.success(emptyList<Map<String, Any?>>())
            return
        }
        try {
            result.success(SmsRelayStore.loadHistory(context))
        } catch (_: Exception) {
            result.success(emptyList<Map<String, Any?>>())
        }
    }

    private fun deleteHistoryItem(call: MethodCall, result: MethodChannel.Result) {
        val context = appContext ?: run {
            result.success(null)
            return
        }
        val id = call.argument<String>("id")?.trim().orEmpty()
        if (id.isNotEmpty()) {
            runCatching { SmsRelayStore.deleteHistoryItem(context, id) }
        }
        result.success(null)
    }

    private fun clearHistory(result: MethodChannel.Result) {
        val context = appContext ?: run {
            result.success(null)
            return
        }
        runCatching { SmsRelayStore.clearHistory(context) }
        result.success(null)
    }

    private fun retryFailedHistory(call: MethodCall, result: MethodChannel.Result) {
        val context = appContext ?: run {
            result.success(0)
            return
        }
        val targetId = call.argument<String>("id")?.trim()?.takeIf { it.isNotEmpty() }
        // A sweep walks the whole history and can take minutes when the
        // endpoint is unreachable. Queuing another one behind it would deliver
        // the same verification code again, once per queued sweep.
        if (!retryInFlight.compareAndSet(false, true)) {
            Log.i(TAG, "A resend sweep is already running; not starting another")
            result.success(0)
            return
        }
        try {
            networkExecutor.execute {
                val deliveredCount = runCatching {
                    SmsRelayReceiver.retryUndelivered(context, targetId)
                }.getOrDefault(0)
                retryInFlight.set(false)
                Handler(Looper.getMainLooper()).post {
                    result.success(deliveredCount)
                }
            }
        } catch (_: Exception) {
            retryInFlight.set(false)
            result.success(0)
        }
    }

    private fun getDeviceHealth(result: MethodChannel.Result) {
        val context = appContext ?: run {
            result.success(emptyMap<String, Any?>())
            return
        }
        try {
            val batteryIntent = context.registerReceiver(
                null,
                android.content.IntentFilter(android.content.Intent.ACTION_BATTERY_CHANGED),
            )
            val level = batteryIntent?.getIntExtra(android.os.BatteryManager.EXTRA_LEVEL, -1) ?: -1
            val scale = batteryIntent?.getIntExtra(android.os.BatteryManager.EXTRA_SCALE, -1) ?: -1
            val batteryPercent = if (level >= 0 && scale > 0) (level * 100) / scale else null
            val status = batteryIntent?.getIntExtra(android.os.BatteryManager.EXTRA_STATUS, -1) ?: -1
            val plugged = batteryIntent?.getIntExtra(android.os.BatteryManager.EXTRA_PLUGGED, 0) ?: 0
            val charging = status == android.os.BatteryManager.BATTERY_STATUS_CHARGING ||
                status == android.os.BatteryManager.BATTERY_STATUS_FULL ||
                plugged != 0
            val powerSource = when (plugged) {
                android.os.BatteryManager.BATTERY_PLUGGED_AC -> "AC"
                android.os.BatteryManager.BATTERY_PLUGGED_USB -> "USB"
                android.os.BatteryManager.BATTERY_PLUGGED_WIRELESS -> "Wireless"
                else -> if (charging) "Charging" else "Battery"
            }
            val rawTemp = batteryIntent?.getIntExtra(android.os.BatteryManager.EXTRA_TEMPERATURE, -1) ?: -1
            val temperatureCelsius = if (rawTemp > 0) rawTemp / 10.0 else null

            var networkType = "Offline"
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? android.net.ConnectivityManager
            if (cm != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val activeNet = cm.activeNetwork
                val caps = if (activeNet != null) cm.getNetworkCapabilities(activeNet) else null
                if (caps != null) {
                    val parts = mutableListOf<String>()
                    if (caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI)) parts.add("Wi-Fi")
                    if (caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_CELLULAR)) parts.add("Cellular")
                    if (caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_ETHERNET)) parts.add("Ethernet")
                    if (caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN)) parts.add("VPN")
                    networkType = if (parts.isEmpty()) "Connected" else parts.joinToString("+")
                }
            }
            result.success(
                mapOf(
                    "batteryPercent" to batteryPercent,
                    "charging" to charging,
                    "powerSource" to powerSource,
                    "temperatureCelsius" to temperatureCelsius,
                    "networkType" to networkType,
                ),
            )
        } catch (_: Exception) {
            result.success(emptyMap<String, Any?>())
        }
    }
}
