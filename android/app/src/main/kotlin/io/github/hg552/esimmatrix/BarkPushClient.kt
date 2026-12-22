package io.github.hg552.esimmatrix

import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URI
import java.net.URL
import java.nio.charset.StandardCharsets
import javax.net.ssl.HttpsURLConnection

internal data class BarkEndpointConfig(
    val serverUrl: String,
    val deviceKey: String,
)

internal object BarkPushClient {
    const val DEFAULT_SERVER_URL = "https://api.day.app"
    const val DEFAULT_GROUP = "eSIM-Matrix"
    private const val OFFICIAL_BARK_HOST = "api.day.app"
    private const val CONNECT_TIMEOUT_MS = 6000
    private const val READ_TIMEOUT_MS = 6000
    private const val MAX_HEADER_BYTES = 8 * 1024
    private const val MAX_BODY_BYTES = 8 * 1024
    private const val MAX_DEVICE_KEY_LENGTH = 256
    private const val MAX_GROUP_LENGTH = 64
    private const val MAX_TITLE_UTF16_UNITS = 180
    private const val MAX_SUBTITLE_UTF16_UNITS = 180
    private const val MAX_BODY_UTF16_UNITS = 3200

    private val invalidKeyChars = Regex("[\\s/?#\\p{Cc}\\p{Cf}]")
    private val controlChars = Regex("[\\p{Cc}\\p{Cf}]+")

    fun normalizeServerUrl(rawServerUrl: String?): String {
        val candidate = rawServerUrl?.trim().orEmpty().ifEmpty { DEFAULT_SERVER_URL }
        val normalized = SmsRelayEndpointValidator.normalize(candidate).trimEnd('/')
        val uri = URI(normalized)
        require(uri.rawQuery == null) { "invalid_endpoint" }
        val rawPath = uri.rawPath.orEmpty().trimEnd('/')
        val cleanPath = if (rawPath.equals("/push", ignoreCase = true) ||
            rawPath.endsWith("/push", ignoreCase = true)
        ) {
            rawPath.substring(0, rawPath.length - "/push".length).trimEnd('/')
        } else {
            rawPath
        }
        // Official api.day.app has no subpath prefix; any non-empty path here
        // means a device key was accidentally pasted into the server URL field.
        if (uri.host.equals(OFFICIAL_BARK_HOST, ignoreCase = true)) {
            require(cleanPath.isEmpty()) { "invalid_endpoint" }
        }
        return buildBaseUrl(uri, cleanPath)
    }

    fun normalizeDeviceKey(rawDeviceKey: String): String {
        val key = rawDeviceKey.trim().trim('/')
        require(key.isNotEmpty() && key.length <= MAX_DEVICE_KEY_LENGTH) { "invalid_bark_key" }
        require(!invalidKeyChars.containsMatchIn(key)) { "invalid_bark_key" }
        require(!key.equals("push", ignoreCase = true)) { "invalid_bark_key" }
        return key
    }

    fun normalizeGroup(rawGroup: String?): String {
        val cleaned = rawGroup?.replace(controlChars, " ")?.trim().orEmpty()
        if (cleaned.isEmpty()) return DEFAULT_GROUP
        return truncateSafely(cleaned, MAX_GROUP_LENGTH)
    }

    /**
     * Parses a full Bark push URL (e.g. `https://api.day.app/MyKey` or
     * `https://example.com/bark/MyKey/`) by splitting only the final path
     * segment as the device key and preserving any self-hosted path prefix.
     */
    fun parseFullPushUrl(rawFullUrl: String): BarkEndpointConfig {
        val trimmed = rawFullUrl.trim()
        require(trimmed.isNotEmpty()) { "invalid_endpoint" }
        val normalized = SmsRelayEndpointValidator.normalize(trimmed).trimEnd('/')
        val uri = URI(normalized)
        require(uri.rawQuery == null) { "invalid_endpoint" }
        val segments = uri.rawPath.orEmpty().trim('/').split('/').filter { it.isNotEmpty() }
        require(segments.isNotEmpty()) { "bark_key_required" }
        val extractedKey = normalizeDeviceKey(segments.last())
        val prefixSegments = segments.dropLast(1)
        val prefixPath = if (prefixSegments.isEmpty()) "" else "/" + prefixSegments.joinToString("/")
        val baseUrl = normalizeServerUrl(buildBaseUrl(uri, prefixPath))
        return BarkEndpointConfig(
            serverUrl = baseUrl,
            deviceKey = extractedKey,
        )
    }

    /**
     * Resolves Bark server URL and device key cleanly:
     * - Full-URL import (`rawFullUrl`) must not conflict with manual serverUrl/deviceKey fields.
     * - Changing the normalized server URL requires explicitly supplying a device key so an old
     *   credential is never sent to a different server.
     */
    fun resolveEndpointAndKey(
        rawServerUrl: String?,
        rawDeviceKey: String?,
        rawFullUrl: String? = null,
        existingServerUrl: String? = null,
        existingKey: String? = null,
    ): BarkEndpointConfig {
        val trimmedFull = rawFullUrl?.trim().orEmpty()
        val trimmedServer = rawServerUrl?.trim().orEmpty()
        val trimmedKey = rawDeviceKey?.trim().orEmpty()

        if (trimmedFull.isNotEmpty()) {
            val existingNorm = existingServerUrl?.let { runCatching { normalizeServerUrl(it) }.getOrNull() }
            val serverConflicts = trimmedServer.isNotEmpty() && trimmedServer != existingNorm
            require(!serverConflicts && trimmedKey.isEmpty()) { "bark_input_conflict" }
            return parseFullPushUrl(trimmedFull)
        }

        val effectiveServerInput = when {
            rawServerUrl == null -> existingServerUrl
            trimmedServer.isEmpty() -> DEFAULT_SERVER_URL
            else -> trimmedServer
        }
        val targetServerUrl = normalizeServerUrl(effectiveServerInput)
        val normalizedExistingServer = existingServerUrl
            ?.let { runCatching { normalizeServerUrl(it) }.getOrNull() }

        if (trimmedKey.isNotEmpty()) {
            return BarkEndpointConfig(
                serverUrl = targetServerUrl,
                deviceKey = normalizeDeviceKey(trimmedKey),
            )
        }

        if (normalizedExistingServer != null && targetServerUrl != normalizedExistingServer) {
            throw IllegalArgumentException("bark_key_required")
        }

        val fallbackKey = existingKey?.trim().orEmpty()
        require(fallbackKey.isNotEmpty()) { "bark_key_required" }
        return BarkEndpointConfig(
            serverUrl = targetServerUrl,
            deviceKey = normalizeDeviceKey(fallbackKey),
        )
    }

    fun buildPushUrl(serverUrl: String): String {
        val base = normalizeServerUrl(serverUrl)
        return "$base/push"
    }

    internal fun buildPayload(
        deviceKey: String,
        title: String,
        body: String,
        subtitle: String? = null,
        group: String? = null,
        level: String? = null,
        copy: String? = null,
        autoCopy: Boolean = false,
        call: Boolean = false,
    ): JSONObject {
        val safeTitle = truncateSafely(sanitizeSingleLine(title), MAX_TITLE_UTF16_UNITS).ifEmpty { DEFAULT_GROUP }
        val safeBody = truncateSafely(body.trim(), MAX_BODY_UTF16_UNITS).ifEmpty { safeTitle }
        val payload = JSONObject()
            .put("device_key", normalizeDeviceKey(deviceKey))
            .put("title", safeTitle)
            .put("body", safeBody)
            .put("isArchive", "1")
        val cleanSubtitle = subtitle?.let(::sanitizeSingleLine)?.takeIf { it.isNotEmpty() }
        if (cleanSubtitle != null) {
            payload.put("subtitle", truncateSafely(cleanSubtitle, MAX_SUBTITLE_UTF16_UNITS))
        }
        val cleanGroup = normalizeGroup(group)
        payload.put("group", cleanGroup)
        val cleanLevel = level?.trim()?.takeIf { it in setOf("active", "timeSensitive", "passive", "critical") }
        if (cleanLevel != null) {
            payload.put("level", cleanLevel)
        }
        val cleanCopy = copy?.trim()?.takeIf { it.isNotEmpty() }
        if (cleanCopy != null) {
            payload.put("copy", cleanCopy)
            if (autoCopy) {
                payload.put("autoCopy", "1")
            }
        }
        if (call) {
            payload.put("call", "1")
        }
        return payload
    }

    fun sendSms(
        serverUrl: String,
        deviceKey: String,
        groupPrefix: String?,
        sender: String,
        body: String,
        origin: SmsRelayOrigin = SmsRelayOrigin(),
    ): String? {
        val otp = TelegramBotClient.extractOtp(body)
        val safeSender = truncateSafely(sanitizeSingleLine(sender), 96).ifEmpty { "未知发件人" }
        val title = if (otp != null) {
            "🔑 验证码 $otp · $safeSender"
        } else {
            "📩 $safeSender"
        }
        val baseGroup = normalizeGroup(groupPrefix)
        val smsGroup = when {
            !origin.carrierName.isNullOrBlank() -> "$baseGroup · ${sanitizeSingleLine(origin.carrierName)}"
            origin.slotIndex != null && origin.slotIndex >= 0 -> "$baseGroup · SIM ${origin.slotIndex + 1}"
            else -> "$baseGroup · 短信"
        }
        return sendNotification(
            serverUrl = serverUrl,
            deviceKey = deviceKey,
            group = smsGroup,
            title = title,
            subtitle = origin.label,
            body = body,
            level = if (otp != null) "timeSensitive" else "active",
            copy = otp,
            autoCopy = otp != null,
            call = false,
        )
    }

    fun sendCallAlert(
        serverUrl: String,
        deviceKey: String,
        groupPrefix: String?,
        caller: String,
        origin: SmsRelayOrigin = SmsRelayOrigin(),
        ringCall: Boolean = true,
    ): String? {
        val safeCaller = truncateSafely(sanitizeSingleLine(caller), 96).ifEmpty { "未知号码" }
        val baseGroup = normalizeGroup(groupPrefix)
        val hasNumericCaller = safeCaller.any { it.isDigit() }
        return sendNotification(
            serverUrl = serverUrl,
            deviceKey = deviceKey,
            group = "$baseGroup · 来电",
            title = "📞 来电提醒：$safeCaller",
            subtitle = origin.label,
            body = "收到呼入电话振铃提醒\n主叫号码：$safeCaller\n卡槽：${origin.label}",
            level = "timeSensitive",
            copy = if (hasNumericCaller) safeCaller else null,
            autoCopy = false,
            call = ringCall,
        )
    }

    fun sendTestMessage(
        serverUrl: String,
        deviceKey: String,
        groupPrefix: String?,
    ): String? {
        val baseGroup = normalizeGroup(groupPrefix)
        return sendNotification(
            serverUrl = serverUrl,
            deviceKey = deviceKey,
            group = baseGroup,
            title = "✅ eSIM-Matrix Bark 推送测试",
            subtitle = "连通性验证成功 · 验证码 888666",
            body = "这是一条来自 eSIM-Matrix 的 Bark 推送测试消息，已开启短信、来电、切卡与低电量告警支持。",
            level = "timeSensitive",
            copy = "888666",
            autoCopy = true,
            call = false,
        )
    }

    fun sendNotification(
        serverUrl: String,
        deviceKey: String,
        group: String?,
        title: String,
        body: String,
        subtitle: String? = null,
        level: String? = "active",
        copy: String? = null,
        autoCopy: Boolean = false,
        call: Boolean = false,
    ): String? {
        if (serverUrl.isBlank() || deviceKey.isBlank()) return "bark_config_missing"
        val pushUrl = try {
            buildPushUrl(serverUrl)
        } catch (error: IllegalArgumentException) {
            return error.message ?: "invalid_endpoint"
        }
        val payload = try {
            buildPayload(
                deviceKey = deviceKey,
                title = title,
                body = body,
                subtitle = subtitle,
                group = group,
                level = level,
                copy = copy,
                autoCopy = autoCopy,
                call = call,
            ).toString()
        } catch (error: IllegalArgumentException) {
            return error.message ?: "invalid_bark_key"
        }
        return try {
            post(pushUrl, payload)
        } catch (error: IllegalArgumentException) {
            error.message ?: "invalid_endpoint"
        } catch (_: Exception) {
            "network_error"
        }
    }

    internal fun isNonRetryableError(errorCode: String): Boolean {
        if (errorCode in setOf(
                "bark_config_missing",
                "invalid_endpoint",
                "https_required",
                "invalid_bark_key",
                "bark_input_conflict",
                "bark_key_required",
            )
        ) {
            return true
        }
        if (errorCode == "http_408" || errorCode == "http_429" || errorCode == "bark_api_429") {
            return false
        }
        return errorCode in setOf(
            "http_400",
            "http_401",
            "http_403",
            "http_404",
            "http_405",
            "http_410",
            "http_413",
            "http_414",
            "http_422",
            "bark_api_400",
            "bark_api_401",
            "bark_api_403",
            "bark_api_404",
        )
    }

    /**
     * Bark `/push` returns HTTP 200 with a JSON receipt `{"code":200,...}`.
     * Empty bodies, proxy HTML pages, missing `code`, or non-numeric `code`
     * are rejected so failed deliveries are never misreported as succeeded.
     */
    internal fun evaluateResponse(statusCode: Int, responseBody: String): String? {
        if (statusCode !in 200..299) {
            return if (statusCode > 0) "http_$statusCode" else "network_error"
        }
        val trimmed = responseBody.trim()
        if (trimmed.isEmpty()) return "bark_invalid_response"
        val json = runCatching { JSONObject(trimmed) }.getOrNull() ?: return "bark_invalid_response"
        val rawCode = json.opt("code")
        if (rawCode !is Number) return "bark_invalid_response"
        val apiCode = rawCode.toInt()
        return if (apiCode in 200..299) null else "bark_api_$apiCode"
    }

    private fun post(pushUrl: String, payload: String): String? {
        val uri = URI(pushUrl)
        val (statusCode, responseBody, framingError) = if (uri.scheme.equals("https", ignoreCase = true)) {
            postHttps(pushUrl, payload)
        } else {
            postPlainHttp(uri, payload)
        }
        if (framingError != null) return framingError
        return evaluateResponse(statusCode, responseBody)
    }

    private fun postHttps(pushUrl: String, payload: String): Triple<Int, String, String?> {
        val connection = URL(pushUrl).openConnection() as? HttpsURLConnection
            ?: throw IllegalArgumentException("https_required")
        try {
            connection.requestMethod = "POST"
            connection.connectTimeout = CONNECT_TIMEOUT_MS
            connection.readTimeout = READ_TIMEOUT_MS
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            connection.setRequestProperty("Accept", "application/json")

            val bytes = payload.toByteArray(StandardCharsets.UTF_8)
            connection.setFixedLengthStreamingMode(bytes.size)
            connection.outputStream.use { output -> output.write(bytes) }

            val statusCode = connection.responseCode
            val declaredLength = connection.contentLengthLong
            val stream = if (statusCode in 200..299) connection.inputStream else connection.errorStream
            if (declaredLength > MAX_BODY_BYTES) {
                stream?.close()
                return Triple(statusCode, "", "bark_invalid_response")
            }
            val bodyBytes = readBoundedBytes(stream, MAX_BODY_BYTES + 1)
            if (bodyBytes.size > MAX_BODY_BYTES) {
                return Triple(statusCode, "", "bark_invalid_response")
            }
            if (declaredLength >= 0 && bodyBytes.size.toLong() != declaredLength) {
                return Triple(statusCode, "", "bark_incomplete_response")
            }
            return Triple(statusCode, String(bodyBytes, StandardCharsets.UTF_8), null)
        } finally {
            connection.disconnect()
        }
    }

    internal fun parsePlainHttpResponse(input: InputStream): Triple<Int, String, String?> {
        val headerOut = ByteArrayOutputStream()
        val tail = ByteArray(4)
        var tailLen = 0
        var headerComplete = false
        while (headerOut.size() < MAX_HEADER_BYTES) {
            val b = input.read()
            if (b < 0) break
            headerOut.write(b)
            if (tailLen < 4) {
                tail[tailLen++] = b.toByte()
            } else {
                tail[0] = tail[1]
                tail[1] = tail[2]
                tail[2] = tail[3]
                tail[3] = b.toByte()
            }
            if (tailLen == 4 &&
                tail[0] == '\r'.code.toByte() &&
                tail[1] == '\n'.code.toByte() &&
                tail[2] == '\r'.code.toByte() &&
                tail[3] == '\n'.code.toByte()
            ) {
                headerComplete = true
                break
            }
        }
        if (!headerComplete) {
            return Triple(0, "", "bark_invalid_response")
        }
        val headerText = String(headerOut.toByteArray(), StandardCharsets.ISO_8859_1)
        val lines = headerText.split("\r\n")
        val statusLine = lines.firstOrNull().orEmpty()
        val statusCode = statusLine.split(' ').getOrNull(1)?.toIntOrNull() ?: 0
        var isChunked = false
        var contentLength: Int? = null
        for (i in 1 until lines.size) {
            val line = lines[i]
            if (line.isEmpty()) break
            val colon = line.indexOf(':')
            if (colon <= 0) continue
            val name = line.substring(0, colon).trim().lowercase()
            val value = line.substring(colon + 1).trim()
            if (name == "transfer-encoding" && value.contains("chunked", ignoreCase = true)) {
                isChunked = true
            } else if (name == "content-length") {
                contentLength = value.toIntOrNull() ?: return Triple(statusCode, "", "bark_invalid_response")
            }
        }
        if (isChunked) {
            val rawBody = readBoundedBytes(input, MAX_BODY_BYTES + 1024)
            val decoded = decodeChunkedBytes(rawBody)
                ?: return Triple(statusCode, "", "bark_incomplete_response")
            if (decoded.size > MAX_BODY_BYTES) {
                return Triple(statusCode, "", "bark_invalid_response")
            }
            return Triple(statusCode, String(decoded, StandardCharsets.UTF_8), null)
        }
        if (contentLength != null) {
            if (contentLength < 0 || contentLength > MAX_BODY_BYTES) {
                return Triple(statusCode, "", "bark_invalid_response")
            }
            val bodyBytes = readExactBytes(input, contentLength)
                ?: return Triple(statusCode, "", "bark_incomplete_response")
            return Triple(statusCode, String(bodyBytes, StandardCharsets.UTF_8), null)
        }
        val bodyBytes = readBoundedBytes(input, MAX_BODY_BYTES + 1)
        if (bodyBytes.size > MAX_BODY_BYTES) {
            return Triple(statusCode, "", "bark_invalid_response")
        }
        return Triple(statusCode, String(bodyBytes, StandardCharsets.UTF_8), null)
    }

    private fun postPlainHttp(uri: URI, payload: String): Triple<Int, String, String?> {
        val host = uri.host ?: throw IllegalArgumentException("invalid_endpoint")
        val port = if (uri.port != -1) uri.port else 80
        val path = buildString {
            append(uri.rawPath?.takeIf { it.isNotEmpty() } ?: "/")
            uri.rawQuery?.let { append('?').append(it) }
        }
        val bytes = payload.toByteArray(StandardCharsets.UTF_8)
        val head = buildString {
            append("POST ").append(path).append(" HTTP/1.1\r\n")
            append("Host: ").append(host)
            if (port != 80) append(':').append(port)
            append("\r\n")
            append("Content-Type: application/json; charset=utf-8\r\n")
            append("Accept: application/json\r\n")
            append("Content-Length: ").append(bytes.size).append("\r\n")
            append("Connection: close\r\n\r\n")
        }
        Socket().use { socket ->
            socket.connect(InetSocketAddress(host, port), CONNECT_TIMEOUT_MS)
            socket.soTimeout = READ_TIMEOUT_MS
            socket.getOutputStream().let { output ->
                output.write(head.toByteArray(StandardCharsets.US_ASCII))
                output.write(bytes)
                output.flush()
            }
            return parsePlainHttpResponse(socket.getInputStream())
        }
    }

    /**
     * Decodes HTTP/1.1 chunked transfer-encoding bytes.
     * Returns null if any chunk is truncated or the terminating 0-length chunk
     * and trailer terminator are missing.
     */
    internal fun decodeChunkedBytes(raw: ByteArray): ByteArray? {
        val out = ByteArrayOutputStream()
        var idx = 0
        while (idx < raw.size) {
            val lineEnd = indexOfCrlf(raw, idx)
            if (lineEnd < 0) return null
            val sizeHex = String(raw, idx, lineEnd - idx, StandardCharsets.US_ASCII)
                .substringBefore(';')
                .trim()
            val size = sizeHex.toIntOrNull(16) ?: return null
            if (size < 0) return null
            if (size == 0) {
                val afterZero = lineEnd + 2
                // Expect either immediate CRLF (no trailers) or trailers ending with CRLF CRLF
                if (afterZero + 2 <= raw.size &&
                    raw[afterZero] == '\r'.code.toByte() &&
                    raw[afterZero + 1] == '\n'.code.toByte()
                ) {
                    return out.toByteArray()
                }
                var trailerIdx = afterZero
                while (trailerIdx < raw.size) {
                    val nextEnd = indexOfCrlf(raw, trailerIdx)
                    if (nextEnd < 0) return null
                    if (nextEnd == trailerIdx) {
                        return out.toByteArray()
                    }
                    trailerIdx = nextEnd + 2
                }
                return null
            }
            val dataStart = lineEnd + 2
            val dataEnd = dataStart + size
            if (dataEnd + 2 > raw.size) return null
            if (raw[dataEnd] != '\r'.code.toByte() || raw[dataEnd + 1] != '\n'.code.toByte()) {
                return null
            }
            out.write(raw, dataStart, size)
            if (out.size() > MAX_BODY_BYTES) return null
            idx = dataEnd + 2
        }
        return null
    }

    private fun indexOfCrlf(bytes: ByteArray, start: Int): Int {
        for (i in start..bytes.size - 2) {
            if (bytes[i] == '\r'.code.toByte() && bytes[i + 1] == '\n'.code.toByte()) {
                return i
            }
        }
        return -1
    }

    private fun readExactBytes(input: InputStream, expectedLength: Int): ByteArray? {
        val out = ByteArray(expectedLength)
        var offset = 0
        while (offset < expectedLength) {
            val read = input.read(out, offset, expectedLength - offset)
            if (read < 0) return null
            offset += read
        }
        return out
    }

    private fun readBoundedBytes(stream: InputStream?, maxBytes: Int): ByteArray {
        if (stream == null) return ByteArray(0)
        val out = ByteArrayOutputStream()
        val buf = ByteArray(1024)
        var total = 0
        while (total < maxBytes) {
            val read = stream.read(buf, 0, minOf(buf.size, maxBytes - total))
            if (read < 0) break
            out.write(buf, 0, read)
            total += read
        }
        return out.toByteArray()
    }

    private fun buildBaseUrl(uri: URI, path: String): String = buildString {
        append(uri.scheme.lowercase())
        append("://")
        append(uri.host)
        if (uri.port != -1) {
            append(':').append(uri.port)
        }
        if (path.isNotEmpty()) {
            append(path)
        }
    }

    private fun sanitizeSingleLine(value: String): String =
        value.replace(controlChars, " ").replace('\n', ' ').replace('\r', ' ').trim()

    internal fun truncateSafely(value: String, maxUtf16Units: Int): String {
        if (value.length <= maxUtf16Units) return value
        var end = maxUtf16Units
        if (end > 0 && Character.isHighSurrogate(value[end - 1]) && Character.isLowSurrogate(value[end])) {
            end--
        }
        return value.substring(0, end)
    }
}
