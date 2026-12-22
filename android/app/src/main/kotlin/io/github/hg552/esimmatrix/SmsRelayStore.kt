package io.github.hg552.esimmatrix

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.net.URI
import java.net.URISyntaxException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

internal object SmsRelayMode {
    const val WEBHOOK = "webhook"
    const val TELEGRAM = "telegram"
    const val CF_WORKER = "cf_worker"
    const val BARK = "bark"
}

internal data class SmsRelaySettings(
    val mode: String,
    val enabled: Boolean,
    val endpoint: String?,
    val webhookEndpoint: String?,
    val telegramChatId: String?,
    val cfChannelId: String?,
    val token: String?,
    val webhookToken: String?,
    val telegramToken: String?,
    val cfToken: String?,
    val lastDeliveryAtMillis: Long?,
    val lastDeliveryError: String?,
    val barkEnabled: Boolean = false,
    val barkServerUrl: String? = null,
    val barkDeviceKey: String? = null,
    val barkGroup: String? = null,
    val barkPushSms: Boolean = true,
    val barkPushCalls: Boolean = true,
    val barkPushSwitch: Boolean = true,
    val barkPushBattery: Boolean = true,
    val barkLastDeliveryAtMillis: Long? = null,
    val barkLastDeliveryError: String? = null,
    val barkConfigGeneration: Long = 0L,
) {
    val hasBarkCredentials: Boolean
        get() = !barkServerUrl.isNullOrBlank() && !barkDeviceKey.isNullOrBlank()
}

internal object SmsRelayEndpointValidator {
    fun isPrivateOrTailnetHost(rawHost: String): Boolean {
        val host = rawHost.trim().lowercase().removeSurrounding("[", "]")
        if (host == "localhost" || host == "::1" || host.startsWith("fd7a:115c:a1e0:")) {
            return true
        }
        val parts = host.split('.')
        if (parts.size != 4) return false
        val octets = parts.map { it.toIntOrNull() ?: return false }
        if (octets.any { it !in 0..255 }) return false
        val a = octets[0]
        val b = octets[1]
        return a == 127 ||
            a == 10 ||
            (a == 192 && b == 168) ||
            (a == 172 && b in 16..31) ||
            (a == 100 && b in 64..127)
    }

    fun normalize(rawValue: String): String {
        val value = rawValue.trim()
        require(value.isNotEmpty()) { "invalid_endpoint" }

        val uri = try {
            URI(value)
        } catch (error: URISyntaxException) {
            throw IllegalArgumentException("invalid_endpoint", error)
        }
        val host = uri.host
        require(!host.isNullOrBlank()) { "invalid_endpoint" }
        val isHttps = uri.scheme.equals("https", ignoreCase = true)
        val isAllowedHttp = uri.scheme.equals("http", ignoreCase = true) && isPrivateOrTailnetHost(host)
        require(isHttps || isAllowedHttp) { "https_required" }
        require(uri.userInfo == null && uri.fragment == null) { "invalid_endpoint" }
        require(uri.port == -1 || uri.port in 1..65535) { "invalid_endpoint" }
        return value
    }
}
internal object TelegramChatIdValidator {
    private val chatIdPattern = Regex("^-?[1-9][0-9]{0,18}$")

    fun normalize(rawValue: String): String {
        val value = rawValue.trim()
        require(chatIdPattern.matches(value)) { "invalid_chat_id" }
        require(value.toLongOrNull()?.let { it != 0L } == true) { "invalid_chat_id" }
        return value
    }
}

internal data class GatewaySettings(
    val enabled: Boolean,
    val apiToken: String?,
)

internal object SmsRelayStore {
    private const val PREFERENCES = "euicc_nexus_sms_relay"
    private const val KEY_ALIAS = "io.github.hg552.esimmatrix.nexus.sms_relay"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_MODE = "mode"
    private const val KEY_ENDPOINT = "endpoint"
    private const val KEY_WEBHOOK_ENDPOINT = "webhook_endpoint"
    private const val KEY_TELEGRAM_CHAT_ID = "telegram_chat_id"
    private const val KEY_WEBHOOK_TOKEN_IV = "token_iv"
    private const val KEY_WEBHOOK_TOKEN_CIPHERTEXT = "token_ciphertext"
    private const val KEY_TELEGRAM_TOKEN_IV = "telegram_token_iv"
    private const val KEY_TELEGRAM_TOKEN_CIPHERTEXT = "telegram_token_ciphertext"
    private const val KEY_CF_CHANNEL_ID = "cf_channel_id"
    private const val KEY_CF_TOKEN_IV = "cf_token_iv"
    private const val KEY_CF_TOKEN_CIPHERTEXT = "cf_token_ciphertext"
    private const val KEY_LAST_DELIVERY = "last_delivery_at"
    private const val KEY_LAST_ERROR = "last_delivery_error"
    private const val MAX_TOKEN_BYTES = 4096
    private const val GATEWAY_KEY_ALIAS = "io.github.hg552.esimmatrix.gateway"
    private const val BARK_KEY_ALIAS = "io.github.hg552.esimmatrix.bark"
    private const val KEY_GATEWAY_ENABLED = "gateway_enabled"
    private const val KEY_GATEWAY_TOKEN_IV = "gateway_token_iv"
    private const val KEY_GATEWAY_TOKEN_CIPHERTEXT = "gateway_token_ciphertext"
    private const val KEY_BARK_ENABLED = "bark_enabled"
    private const val KEY_BARK_SERVER_URL = "bark_server_url"
    private const val KEY_BARK_KEY_IV = "bark_key_iv"
    private const val KEY_BARK_KEY_CIPHERTEXT = "bark_key_ciphertext"
    private const val KEY_BARK_GROUP = "bark_group"
    private const val KEY_BARK_PUSH_SMS = "bark_push_sms"
    private const val KEY_BARK_PUSH_CALLS = "bark_push_calls"
    private const val KEY_BARK_PUSH_SWITCH = "bark_push_switch"
    private const val KEY_BARK_PUSH_BATTERY = "bark_push_battery"
    private const val KEY_BARK_LAST_DELIVERY = "bark_last_delivery_at"
    private const val KEY_BARK_LAST_ERROR = "bark_last_delivery_error"
    private const val KEY_BARK_GENERATION = "bark_config_generation"
    private val apiTokenPattern = Regex("^[A-Za-z0-9_-]{43}$")
    private const val KEY_SMS_HISTORY = "sms_history_v1"
    private const val MAX_HISTORY_ITEMS = 100

    @Synchronized
    fun load(context: Context): SmsRelaySettings {
        val preferences = preferences(context)
        val mode = when (preferences.getString(KEY_MODE, null)) {
            SmsRelayMode.WEBHOOK -> SmsRelayMode.WEBHOOK
            SmsRelayMode.CF_WORKER -> SmsRelayMode.CF_WORKER
            else -> SmsRelayMode.TELEGRAM
        }
        val endpoint = preferences.getString(KEY_ENDPOINT, null)
        val webhookEndpoint = preferences.getString(KEY_WEBHOOK_ENDPOINT, null)
            ?: endpoint?.takeIf { !it.contains(".workers.dev", ignoreCase = true) }
        val telegramChatId = preferences.getString(KEY_TELEGRAM_CHAT_ID, null)?.let { raw ->
            runCatching { TelegramChatIdValidator.normalize(raw) }.getOrNull()
        }
        val cfChannelId = preferences.getString(KEY_CF_CHANNEL_ID, null)?.trim()?.takeIf(String::isNotEmpty)
        val webhookToken = try {
            decryptToken(
                preferences.getString(KEY_WEBHOOK_TOKEN_IV, null),
                preferences.getString(KEY_WEBHOOK_TOKEN_CIPHERTEXT, null),
            )
        } catch (_: Exception) {
            null
        }
        val telegramToken = try {
            decryptToken(
                preferences.getString(KEY_TELEGRAM_TOKEN_IV, null),
                preferences.getString(KEY_TELEGRAM_TOKEN_CIPHERTEXT, null),
            )
        } catch (_: Exception) {
            null
        }
        val cfToken = try {
            decryptToken(
                preferences.getString(KEY_CF_TOKEN_IV, null),
                preferences.getString(KEY_CF_TOKEN_CIPHERTEXT, null),
            )
        } catch (_: Exception) {
            null
        }
        val barkServerUrl = preferences.getString(KEY_BARK_SERVER_URL, null)
            ?.trim()
            ?.takeIf(String::isNotEmpty)
            ?.let { raw -> runCatching { BarkPushClient.normalizeServerUrl(raw) }.getOrNull() }
        val barkDeviceKey = try {
            decryptToken(
                preferences.getString(KEY_BARK_KEY_IV, null),
                preferences.getString(KEY_BARK_KEY_CIPHERTEXT, null),
                BARK_KEY_ALIAS,
            )
        } catch (_: Exception) {
            null
        }
        val barkGroup = preferences.getString(KEY_BARK_GROUP, null)
            ?.trim()
            ?.takeIf(String::isNotEmpty)
        val hasBark = !barkServerUrl.isNullOrBlank() && !barkDeviceKey.isNullOrBlank()
        val barkEnabled = preferences.getBoolean(KEY_BARK_ENABLED, false) && hasBark
        val barkLastDelivery = if (preferences.contains(KEY_BARK_LAST_DELIVERY)) {
            preferences.getLong(KEY_BARK_LAST_DELIVERY, 0L)
        } else {
            null
        }
        val barkGeneration = preferences.getLong(KEY_BARK_GENERATION, 0L)

        val activeToken = when (mode) {
            SmsRelayMode.TELEGRAM -> telegramToken
            SmsRelayMode.CF_WORKER -> cfToken
            else -> webhookToken
        }
        val hasTelegram = !telegramChatId.isNullOrBlank() && !telegramToken.isNullOrBlank()
        val hasWebhook = !webhookEndpoint.isNullOrBlank() && !webhookToken.isNullOrBlank()
        val hasCf = !endpoint.isNullOrBlank() && !cfChannelId.isNullOrBlank() && !cfToken.isNullOrBlank()
        val configured = when (mode) {
            SmsRelayMode.TELEGRAM -> hasTelegram || hasWebhook
            SmsRelayMode.CF_WORKER -> hasCf || hasWebhook
            else -> hasWebhook || hasTelegram
        }
        val enabled = preferences.getBoolean(KEY_ENABLED, false) && configured
        val lastDelivery = if (preferences.contains(KEY_LAST_DELIVERY)) {
            preferences.getLong(KEY_LAST_DELIVERY, 0L)
        } else {
            null
        }
        return SmsRelaySettings(
            mode = mode,
            enabled = enabled,
            endpoint = if (mode == SmsRelayMode.WEBHOOK) (webhookEndpoint ?: endpoint) else endpoint,
            webhookEndpoint = webhookEndpoint,
            telegramChatId = telegramChatId,
            cfChannelId = cfChannelId,
            token = activeToken,
            webhookToken = webhookToken,
            telegramToken = telegramToken,
            cfToken = cfToken,
            lastDeliveryAtMillis = lastDelivery,
            lastDeliveryError = preferences.getString(KEY_LAST_ERROR, null),
            barkEnabled = barkEnabled,
            barkServerUrl = barkServerUrl,
            barkDeviceKey = barkDeviceKey,
            barkGroup = barkGroup,
            barkPushSms = preferences.getBoolean(KEY_BARK_PUSH_SMS, true),
            barkPushCalls = preferences.getBoolean(KEY_BARK_PUSH_CALLS, true),
            barkPushSwitch = preferences.getBoolean(KEY_BARK_PUSH_SWITCH, true),
            barkPushBattery = preferences.getBoolean(KEY_BARK_PUSH_BATTERY, true),
            barkLastDeliveryAtMillis = barkLastDelivery,
            barkLastDeliveryError = preferences.getString(KEY_BARK_LAST_ERROR, null),
            barkConfigGeneration = barkGeneration,
        )
    }

    @Synchronized
    fun save(
        context: Context,
        rawMode: String,
        rawEndpoint: String?,
        rawTelegramChatId: String?,
        rawCfChannelId: String? = null,
        rawToken: String?,
        enabled: Boolean,
    ) {
        check(Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) { "secure_storage_unavailable" }
        val mode = rawMode.trim()
        require(mode == SmsRelayMode.WEBHOOK || mode == SmsRelayMode.TELEGRAM || mode == SmsRelayMode.CF_WORKER) { "invalid_mode" }
        val existing = load(context)
        val endpoint = if (mode == SmsRelayMode.WEBHOOK || mode == SmsRelayMode.CF_WORKER) {
            val value = rawEndpoint?.trim()?.takeIf(String::isNotEmpty) ?: existing.endpoint.orEmpty()
            SmsRelayEndpointValidator.normalize(value)
        } else {
            existing.endpoint
        }
        val telegramChatId = if (mode == SmsRelayMode.TELEGRAM) {
            val value = rawTelegramChatId?.trim()?.takeIf(String::isNotEmpty)
                ?: existing.telegramChatId.orEmpty()
            TelegramChatIdValidator.normalize(value)
        } else {
            existing.telegramChatId
        }
        val cfChannelId = if (mode == SmsRelayMode.CF_WORKER) {
            val value = rawCfChannelId?.trim()?.takeIf(String::isNotEmpty)
                ?: existing.cfChannelId.orEmpty()
            require(value.matches(Regex("^[a-zA-Z0-9_-]{4,64}$"))) { "invalid_channel_id" }
            value
        } else {
            existing.cfChannelId
        }
        val suppliedToken = rawToken?.trim()?.takeIf(String::isNotEmpty)
        val token = suppliedToken ?: when (mode) {
            SmsRelayMode.TELEGRAM -> existing.telegramToken
            SmsRelayMode.CF_WORKER -> existing.cfToken
            else -> existing.webhookToken
        }
        require(!token.isNullOrBlank()) { "token_required" }
        require(token.toByteArray(Charsets.UTF_8).size <= MAX_TOKEN_BYTES) { "token_too_large" }
        if (mode == SmsRelayMode.CF_WORKER) {
            require(SmsRelayCfWorkerClient.parseSecretKeyBytes(token) != null) { "invalid_cf_secret" }
        }

        val editor = preferences(context).edit()
            .putString(KEY_MODE, mode)
            .putBoolean(KEY_ENABLED, enabled)
            .remove(KEY_LAST_ERROR)
        if (mode == SmsRelayMode.CF_WORKER) {
            editor.putString(KEY_ENDPOINT, endpoint)
            editor.putString(KEY_CF_CHANNEL_ID, cfChannelId)
        } else if (mode == SmsRelayMode.WEBHOOK) {
            editor.putString(KEY_ENDPOINT, endpoint)
            editor.putString(KEY_WEBHOOK_ENDPOINT, endpoint)
        } else {
            editor.putString(KEY_TELEGRAM_CHAT_ID, telegramChatId)
        }
        if (suppliedToken != null) {
            when (mode) {
                SmsRelayMode.TELEGRAM -> encryptToken(editor, suppliedToken, KEY_TELEGRAM_TOKEN_IV, KEY_TELEGRAM_TOKEN_CIPHERTEXT)
                SmsRelayMode.CF_WORKER -> encryptToken(editor, suppliedToken, KEY_CF_TOKEN_IV, KEY_CF_TOKEN_CIPHERTEXT)
                else -> encryptToken(editor, suppliedToken, KEY_WEBHOOK_TOKEN_IV, KEY_WEBHOOK_TOKEN_CIPHERTEXT)
            }
        }
        check(editor.commit()) { "storage_error" }
    }

    @Synchronized
    fun saveBark(
        context: Context,
        enabled: Boolean,
        rawServerUrl: String?,
        rawDeviceKey: String?,
        rawFullUrl: String? = null,
        rawGroup: String?,
        pushSms: Boolean = true,
        pushCalls: Boolean = true,
        pushSwitch: Boolean = true,
        pushBattery: Boolean = true,
    ) {
        check(Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) { "secure_storage_unavailable" }
        val existing = load(context)
        val parsed = BarkPushClient.resolveEndpointAndKey(
            rawServerUrl = rawServerUrl,
            rawDeviceKey = rawDeviceKey,
            rawFullUrl = rawFullUrl,
            existingServerUrl = existing.barkServerUrl,
            existingKey = existing.barkDeviceKey,
        )
        require(parsed.deviceKey.toByteArray(Charsets.UTF_8).size <= MAX_TOKEN_BYTES) { "token_too_large" }
        val group = BarkPushClient.normalizeGroup(rawGroup)
        val nextGeneration = existing.barkConfigGeneration + 1L
        val editor = preferences(context).edit()
            .putBoolean(KEY_BARK_ENABLED, enabled)
            .putString(KEY_BARK_SERVER_URL, parsed.serverUrl)
            .putString(KEY_BARK_GROUP, group)
            .putBoolean(KEY_BARK_PUSH_SMS, pushSms)
            .putBoolean(KEY_BARK_PUSH_CALLS, pushCalls)
            .putBoolean(KEY_BARK_PUSH_SWITCH, pushSwitch)
            .putBoolean(KEY_BARK_PUSH_BATTERY, pushBattery)
            .putLong(KEY_BARK_GENERATION, nextGeneration)
            .remove(KEY_BARK_LAST_ERROR)
        val shouldPersistKey = !rawDeviceKey.isNullOrBlank() ||
            !rawFullUrl.isNullOrBlank() ||
            existing.barkDeviceKey != parsed.deviceKey
        if (shouldPersistKey) {
            encryptToken(
                editor,
                parsed.deviceKey,
                KEY_BARK_KEY_IV,
                KEY_BARK_KEY_CIPHERTEXT,
                BARK_KEY_ALIAS,
            )
        }
        check(editor.commit()) { "storage_error" }
    }

    @Synchronized
    fun clearBark(context: Context) {
        val prefs = preferences(context)
        val nextGeneration = prefs.getLong(KEY_BARK_GENERATION, 0L) + 1L
        val committed = prefs.edit()
            .putBoolean(KEY_BARK_ENABLED, false)
            .putLong(KEY_BARK_GENERATION, nextGeneration)
            .remove(KEY_BARK_SERVER_URL)
            .remove(KEY_BARK_KEY_IV)
            .remove(KEY_BARK_KEY_CIPHERTEXT)
            .remove(KEY_BARK_GROUP)
            .remove(KEY_BARK_PUSH_SMS)
            .remove(KEY_BARK_PUSH_CALLS)
            .remove(KEY_BARK_PUSH_SWITCH)
            .remove(KEY_BARK_PUSH_BATTERY)
            .remove(KEY_BARK_LAST_DELIVERY)
            .remove(KEY_BARK_LAST_ERROR)
            .commit()
        check(committed) { "storage_error" }
        runCatching {
            KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
                .deleteEntry(BARK_KEY_ALIAS)
        }
    }

    @Synchronized
    fun recordBarkDelivery(
        context: Context,
        delivered: Boolean,
        errorCode: String? = null,
        expectedGeneration: Long? = null,
    ) {
        val prefs = preferences(context)
        if (expectedGeneration != null && prefs.getLong(KEY_BARK_GENERATION, 0L) != expectedGeneration) {
            return
        }
        val editor = prefs.edit()
        if (delivered) {
            editor.putLong(KEY_BARK_LAST_DELIVERY, System.currentTimeMillis())
                .remove(KEY_BARK_LAST_ERROR)
        } else {
            editor.putString(KEY_BARK_LAST_ERROR, errorCode ?: "network_error")
        }
        editor.commit()
    }

    @Synchronized
    fun loadGateway(context: Context): GatewaySettings {
        val preferences = preferences(context)
        var token: String? = null
        var tokenUnavailable = false
        try {
            token = decryptToken(
                preferences.getString(KEY_GATEWAY_TOKEN_IV, null),
                preferences.getString(KEY_GATEWAY_TOKEN_CIPHERTEXT, null),
                GATEWAY_KEY_ALIAS,
            )
        } catch (_: Exception) {
            tokenUnavailable = true
        }
        val enabled = preferences.getBoolean(KEY_GATEWAY_ENABLED, false) &&
            !token.isNullOrBlank() && !tokenUnavailable
        if (preferences.getBoolean(KEY_GATEWAY_ENABLED, false) && !enabled) {
            preferences.edit().putBoolean(KEY_GATEWAY_ENABLED, false).commit()
        }
        return GatewaySettings(enabled = enabled, apiToken = token)
    }

    @Synchronized
    fun saveGatewayToken(context: Context, rawToken: String) {
        check(Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) { "secure_storage_unavailable" }
        val token = rawToken.trim()
        require(apiTokenPattern.matches(token)) { "invalid_api_token" }
        val editor = preferences(context).edit()
        encryptToken(
            editor,
            token,
            KEY_GATEWAY_TOKEN_IV,
            KEY_GATEWAY_TOKEN_CIPHERTEXT,
            GATEWAY_KEY_ALIAS,
        )
        check(editor.commit()) { "storage_error" }
    }

    @Synchronized
    fun setGatewayEnabled(context: Context, enabled: Boolean) {
        if (enabled) require(!loadGateway(context).apiToken.isNullOrBlank()) { "token_required" }
        check(preferences(context).edit().putBoolean(KEY_GATEWAY_ENABLED, enabled).commit()) {
            "storage_error"
        }
    }

    @Synchronized
    fun clearGatewayToken(context: Context) {
        check(
            preferences(context).edit()
                .putBoolean(KEY_GATEWAY_ENABLED, false)
                .remove(KEY_GATEWAY_TOKEN_IV)
                .remove(KEY_GATEWAY_TOKEN_CIPHERTEXT)
                .commit(),
        ) { "storage_error" }
        runCatching {
            KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
                .deleteEntry(GATEWAY_KEY_ALIAS)
        }
    }

    @Synchronized
    fun clearToken(context: Context) {
        val committed = preferences(context).edit()
            .putBoolean(KEY_ENABLED, false)
            .remove(KEY_WEBHOOK_TOKEN_IV)
            .remove(KEY_WEBHOOK_TOKEN_CIPHERTEXT)
            .remove(KEY_TELEGRAM_TOKEN_IV)
            .remove(KEY_TELEGRAM_TOKEN_CIPHERTEXT)
            .commit()
        check(committed) { "storage_error" }
        runCatching {
            KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(KEY_ALIAS)
        }
    }

    @Synchronized
    fun recordDelivery(
        context: Context,
        delivered: Boolean,
        errorCode: String? = null,
        sender: String? = null,
        body: String? = null,
        slotIndex: Int? = null,
        carrierName: String? = null,
        receivedAtMillis: Long = System.currentTimeMillis(),
        mode: String = SmsRelayMode.TELEGRAM,
    ) {
        val prefs = preferences(context)
        val editor = prefs.edit()
        if (delivered) {
            editor.putLong(KEY_LAST_DELIVERY, System.currentTimeMillis())
                .remove(KEY_LAST_ERROR)
        } else {
            editor.putString(KEY_LAST_ERROR, errorCode ?: "network_error")
        }
        if (!sender.isNullOrBlank() && !body.isNullOrBlank()) {
            val existingRaw = prefs.getString(KEY_SMS_HISTORY, null)
            val existingArr = runCatching {
                if (existingRaw.isNullOrBlank()) JSONArray() else JSONArray(existingRaw)
            }.getOrDefault(JSONArray())
            val nextArr = JSONArray()
            val item = JSONObject()
                .put("id", UUID.randomUUID().toString())
                .put("sender", sender)
                .put("body", body)
                .put("slotIndex", slotIndex ?: JSONObject.NULL)
                .put("carrierName", carrierName ?: JSONObject.NULL)
                .put("receivedAtMillis", receivedAtMillis)
                .put("mode", mode)
                .put("delivered", delivered)
                .put("errorCode", errorCode ?: JSONObject.NULL)
            nextArr.put(item)
            val limit = minOf(existingArr.length(), MAX_HISTORY_ITEMS - 1)
            for (i in 0 until limit) {
                existingArr.optJSONObject(i)?.let(nextArr::put)
            }
            editor.putString(KEY_SMS_HISTORY, nextArr.toString())
        }
        editor.commit()
    }

    @Synchronized
    fun recordIncomingIfNew(
        context: Context,
        sender: String,
        body: String,
        slotIndex: Int? = null,
        carrierName: String? = null,
        receivedAtMillis: Long = System.currentTimeMillis(),
        mode: String = SmsRelayMode.TELEGRAM,
        dedupWindowMillis: Long = 0L,
        eventType: String = "sms",
        primaryMode: String? = if (mode == SmsRelayMode.BARK) null else mode,
        barkTarget: Boolean = (mode == SmsRelayMode.BARK),
    ): String? {
        if (sender.isBlank() || body.isBlank()) return null
        val prefs = preferences(context)
        val existingRaw = prefs.getString(KEY_SMS_HISTORY, null)
        val existingArr = runCatching {
            if (existingRaw.isNullOrBlank()) JSONArray() else JSONArray(existingRaw)
        }.getOrDefault(JSONArray())
        if (dedupWindowMillis > 0L) {
            val checkCount = minOf(existingArr.length(), 25)
            for (i in 0 until checkCount) {
                val obj = existingArr.optJSONObject(i) ?: continue
                val prevEvent = obj.optString("eventType", "sms")
                val prevSender = obj.optString("sender", "")
                val prevBody = obj.optString("body", "")
                val prevTime = obj.optLong("receivedAtMillis", 0L)
                if (prevEvent == eventType &&
                    prevSender == sender &&
                    prevBody == body &&
                    kotlin.math.abs(receivedAtMillis - prevTime) <= dedupWindowMillis
                ) {
                    return null
                }
            }
        }
        val now = System.currentTimeMillis()
        val id = UUID.randomUUID().toString()
        val nextArr = JSONArray()
        val item = JSONObject()
            .put("id", id)
            .put("eventType", eventType)
            .put("sender", sender)
            .put("body", body)
            .put("slotIndex", slotIndex ?: JSONObject.NULL)
            .put("carrierName", carrierName ?: JSONObject.NULL)
            .put("receivedAtMillis", receivedAtMillis)
            .put("mode", mode)
            .put("primaryMode", primaryMode ?: JSONObject.NULL)
            .put("primaryDelivered", primaryMode == null)
            .put("primaryError", if (primaryMode != null) "sending" else JSONObject.NULL)
            .put("primaryRetryable", true)
            .put("primaryClaimedAtMillis", if (primaryMode != null) now else 0L)
            .put("barkTarget", barkTarget)
            .put("barkDelivered", !barkTarget)
            .put("barkError", if (barkTarget) "sending" else JSONObject.NULL)
            .put("barkRetryable", true)
            .put("barkClaimedAtMillis", if (barkTarget) now else 0L)
            .put("delivered", primaryMode == null && !barkTarget)
            .put("errorCode", "sending")
        nextArr.put(item)
        val limit = minOf(existingArr.length(), MAX_HISTORY_ITEMS - 1)
        for (i in 0 until limit) {
            existingArr.optJSONObject(i)?.let(nextArr::put)
        }
        prefs.edit().putString(KEY_SMS_HISTORY, nextArr.toString()).commit()
        return id
    }

    @Synchronized
    fun loadHistory(context: Context): List<Map<String, Any?>> {
        val raw = preferences(context).getString(KEY_SMS_HISTORY, null)
        if (raw.isNullOrBlank()) return emptyList()
        val arr = runCatching { JSONArray(raw) }.getOrNull() ?: return emptyList()
        val list = ArrayList<Map<String, Any?>>(arr.length())
        for (i in 0 until arr.length()) {
            val obj = arr.optJSONObject(i) ?: continue
            val id = obj.optString("id", "")
            val sender = obj.optString("sender", "")
            val body = obj.optString("body", "")
            if (id.isEmpty() || body.isEmpty()) continue
            val slotIndex = if (obj.isNull("slotIndex")) null else obj.optInt("slotIndex", -1).takeIf { it >= 0 }
            val carrierName = if (obj.isNull("carrierName")) null else obj.optString("carrierName", "").takeIf { it.isNotBlank() }
            val errorCode = if (obj.isNull("errorCode")) null else obj.optString("errorCode", "").takeIf { it.isNotBlank() }
            val mode = obj.optString("mode", SmsRelayMode.TELEGRAM)
            val legacyDelivered = obj.optBoolean("delivered", true)
            val hasPerChannel = obj.has("primaryDelivered") || obj.has("barkTarget")
            val primaryMode = if (hasPerChannel) {
                if (obj.isNull("primaryMode")) null else obj.optString("primaryMode", "").takeIf { it.isNotBlank() }
            } else {
                if (mode == SmsRelayMode.BARK) null else mode
            }
            val barkTarget = if (hasPerChannel) {
                obj.optBoolean("barkTarget", false)
            } else {
                mode == SmsRelayMode.BARK
            }
            val primaryDelivered = if (hasPerChannel) {
                obj.optBoolean("primaryDelivered", primaryMode == null)
            } else {
                primaryMode == null || legacyDelivered
            }
            val barkDelivered = if (hasPerChannel) {
                obj.optBoolean("barkDelivered", !barkTarget)
            } else {
                !barkTarget || legacyDelivered
            }
            val eventType = obj.optString("eventType", if (sender.startsWith("📞 来电:")) "call" else "sms")
            list.add(
                mapOf(
                    "id" to id,
                    "eventType" to eventType,
                    "sender" to sender,
                    "body" to body,
                    "otp" to TelegramBotClient.extractOtp(body),
                    "slotIndex" to slotIndex,
                    "carrierName" to carrierName,
                    "receivedAtMillis" to obj.optLong("receivedAtMillis", 0L),
                    "mode" to mode,
                    "primaryMode" to primaryMode,
                    "primaryDelivered" to primaryDelivered,
                    "primaryRetryable" to obj.optBoolean("primaryRetryable", true),
                    "barkTarget" to barkTarget,
                    "barkDelivered" to barkDelivered,
                    "barkRetryable" to obj.optBoolean("barkRetryable", true),
                    "delivered" to (primaryDelivered && barkDelivered),
                    "errorCode" to errorCode,
                ),
            )
        }
        return list
    }

    @Synchronized
    fun tryClaimForRetry(
        context: Context,
        targetId: String,
        channel: String,
        nowMillis: Long = System.currentTimeMillis(),
        staleClaimMillis: Long = 60_000L,
        includeNonRetryable: Boolean = false,
    ): Boolean {
        val prefs = preferences(context)
        val raw = prefs.getString(KEY_SMS_HISTORY, null) ?: return false
        val arr = runCatching { JSONArray(raw) }.getOrNull() ?: return false
        val deliveredKey = if (channel == "bark") "barkDelivered" else "primaryDelivered"
        val retryableKey = if (channel == "bark") "barkRetryable" else "primaryRetryable"
        val claimKey = if (channel == "bark") "barkClaimedAtMillis" else "primaryClaimedAtMillis"
        val errKey = if (channel == "bark") "barkError" else "primaryError"
        for (i in 0 until arr.length()) {
            val obj = arr.optJSONObject(i) ?: continue
            if (obj.optString("id", "") != targetId) continue
            val alreadyDelivered = if (obj.has(deliveredKey)) {
                obj.optBoolean(deliveredKey, true)
            } else {
                obj.optBoolean("delivered", true)
            }
            if (alreadyDelivered && !includeNonRetryable) return false
            val retryable = obj.optBoolean(retryableKey, true)
            if (!retryable && !includeNonRetryable) return false
            val claimedAt = obj.optLong(claimKey, 0L)
            if (claimedAt > 0L && nowMillis - claimedAt < staleClaimMillis) return false
            obj.put(claimKey, nowMillis)
            obj.put(errKey, "sending")
            prefs.edit().putString(KEY_SMS_HISTORY, arr.toString()).commit()
            return true
        }
        return false
    }

    @Synchronized
    fun markChannelDelivery(
        context: Context,
        targetId: String,
        channel: String,
        delivered: Boolean,
        errorCode: String? = null,
        retryable: Boolean = true,
        expectedBarkGeneration: Long? = null,
    ) {
        val prefs = preferences(context)
        val raw = prefs.getString(KEY_SMS_HISTORY, null) ?: return
        val arr = runCatching { JSONArray(raw) }.getOrNull() ?: return
        var updated = false
        for (i in 0 until arr.length()) {
            val obj = arr.optJSONObject(i) ?: continue
            if (obj.optString("id", "") != targetId) continue
            val mode = obj.optString("mode", SmsRelayMode.TELEGRAM)
            if (!obj.has("primaryDelivered")) {
                val pm = if (mode == SmsRelayMode.BARK) null else mode
                val bt = mode == SmsRelayMode.BARK
                val legDel = obj.optBoolean("delivered", false)
                obj.put("primaryMode", pm ?: JSONObject.NULL)
                obj.put("primaryDelivered", pm == null || legDel)
                obj.put("barkTarget", bt)
                obj.put("barkDelivered", !bt || legDel)
            }
            if (channel == "bark") {
                obj.put("barkDelivered", delivered)
                obj.put("barkError", if (delivered) JSONObject.NULL else (errorCode ?: "network_error"))
                obj.put("barkRetryable", delivered || retryable)
                obj.put("barkClaimedAtMillis", 0L)
            } else {
                obj.put("primaryDelivered", delivered)
                obj.put("primaryError", if (delivered) JSONObject.NULL else (errorCode ?: "network_error"))
                obj.put("primaryRetryable", delivered || retryable)
                obj.put("primaryClaimedAtMillis", 0L)
            }
            val pDel = obj.optBoolean("primaryDelivered", true)
            val bDel = obj.optBoolean("barkDelivered", true)
            val allDelivered = pDel && bDel
            val combinedErr = when {
                allDelivered -> null
                !pDel && !bDel -> {
                    val pe = obj.optString("primaryError", "").takeIf { it.isNotBlank() } ?: "primary_error"
                    val be = obj.optString("barkError", "").takeIf { it.isNotBlank() } ?: "bark_error"
                    "$pe; bark:$be"
                }
                !pDel -> obj.optString("primaryError", "").takeIf { it.isNotBlank() } ?: "network_error"
                else -> "bark:" + (obj.optString("barkError", "").takeIf { it.isNotBlank() } ?: "network_error")
            }
            obj.put("delivered", allDelivered)
            obj.put("errorCode", combinedErr ?: JSONObject.NULL)
            updated = true
            break
        }
        if (updated) {
            val editor = prefs.edit().putString(KEY_SMS_HISTORY, arr.toString())
            if (channel == "bark") {
                if (expectedBarkGeneration == null ||
                    prefs.getLong(KEY_BARK_GENERATION, 0L) == expectedBarkGeneration
                ) {
                    if (delivered) {
                        editor.putLong(KEY_BARK_LAST_DELIVERY, System.currentTimeMillis())
                            .remove(KEY_BARK_LAST_ERROR)
                    } else {
                        editor.putString(KEY_BARK_LAST_ERROR, errorCode ?: "network_error")
                    }
                }
            } else if (delivered) {
                editor.putLong(KEY_LAST_DELIVERY, System.currentTimeMillis())
                    .remove(KEY_LAST_ERROR)
            } else if (errorCode != null) {
                editor.putString(KEY_LAST_ERROR, errorCode)
            }
            editor.commit()
        }
    }

    @Synchronized
    fun markDelivered(
        context: Context,
        targetId: String,
        delivered: Boolean,
        errorCode: String? = null,
    ) {
        val prefs = preferences(context)
        val raw = prefs.getString(KEY_SMS_HISTORY, null) ?: return
        val arr = runCatching { JSONArray(raw) }.getOrNull() ?: return
        var updated = false
        for (i in 0 until arr.length()) {
            val obj = arr.optJSONObject(i) ?: continue
            if (obj.optString("id", "") == targetId) {
                obj.put("delivered", delivered)
                obj.put("errorCode", errorCode ?: JSONObject.NULL)
                updated = true
                break
            }
        }
        if (updated) {
            val editor = prefs.edit().putString(KEY_SMS_HISTORY, arr.toString())
            if (delivered) {
                editor.putLong(KEY_LAST_DELIVERY, System.currentTimeMillis())
                    .remove(KEY_LAST_ERROR)
            }
            editor.commit()
        }
    }

    @Synchronized
    fun deleteHistoryItem(context: Context, targetId: String) {
        val prefs = preferences(context)
        val raw = prefs.getString(KEY_SMS_HISTORY, null) ?: return
        val arr = runCatching { JSONArray(raw) }.getOrNull() ?: return
        val nextArr = JSONArray()
        for (i in 0 until arr.length()) {
            val obj = arr.optJSONObject(i) ?: continue
            if (obj.optString("id", "") != targetId) {
                nextArr.put(obj)
            }
        }
        prefs.edit().putString(KEY_SMS_HISTORY, nextArr.toString()).commit()
    }

    @Synchronized
    fun clearHistory(context: Context) {
        preferences(context).edit().remove(KEY_SMS_HISTORY).commit()
    }

    private fun preferences(context: Context) =
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)

    private fun encryptToken(
        editor: android.content.SharedPreferences.Editor,
        token: String,
        ivKey: String,
        ciphertextKey: String,
        keyAlias: String = KEY_ALIAS,
    ) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey(keyAlias))
        val ciphertext = cipher.doFinal(token.toByteArray(Charsets.UTF_8))
        editor.putString(ivKey, Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .putString(ciphertextKey, Base64.encodeToString(ciphertext, Base64.NO_WRAP))
    }

    private fun decryptToken(
        ivValue: String?,
        ciphertextValue: String?,
        keyAlias: String = KEY_ALIAS,
    ): String? {
        if (ivValue == null || ciphertextValue == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return null
        }
        val iv = Base64.decode(ivValue, Base64.NO_WRAP)
        val ciphertext = Base64.decode(ciphertextValue, Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(keyAlias), GCMParameterSpec(128, iv))
        return cipher.doFinal(ciphertext).toString(Charsets.UTF_8)
    }

    private fun getOrCreateKey(keyAlias: String = KEY_ALIAS): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keyStore.getKey(keyAlias, null) as? SecretKey)?.let { return it }

        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(
                keyAlias,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true)
                .build(),
        )
        return generator.generateKey()
    }
}
