package io.github.hg552.esimmatrix

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.nio.charset.StandardCharsets

class BarkPushClientTest {
    @Test
    fun normalizesDefaultAndSelfHostedServerUrls() {
        assertEquals("https://api.day.app", BarkPushClient.normalizeServerUrl(null))
        assertEquals("https://api.day.app", BarkPushClient.normalizeServerUrl("   "))
        assertEquals("https://bark.example.com", BarkPushClient.normalizeServerUrl(" https://bark.example.com/ "))
        assertEquals("https://bark.example.com", BarkPushClient.normalizeServerUrl("https://bark.example.com/push"))
        assertEquals(
            "https://bark.example.com:8443/bark",
            BarkPushClient.normalizeServerUrl("https://bark.example.com:8443/bark/push/"),
        )
        assertEquals(
            "http://192.168.1.50:8080",
            BarkPushClient.normalizeServerUrl("http://192.168.1.50:8080/push"),
        )
        assertEquals(
            "http://100.100.10.20:8080/push",
            BarkPushClient.buildPushUrl("http://100.100.10.20:8080/"),
        )
    }

    @Test
    fun rejectsInsecureQueryOrKeyInOfficialServerUrl() {
        listOf(
            "http://bark.example.com",
            "https://bark.example.com/push?foo=bar",
            "https://user:pass@bark.example.com",
            "https://bark.example.com#frag",
            "https://api.day.app/SecretKeyInPath",
        ).forEach { url ->
            assertThrows(IllegalArgumentException::class.java) {
                BarkPushClient.normalizeServerUrl(url)
            }
        }
    }

    @Test
    fun parsesFullPushUrlsPreservingSelfHostedSubpath() {
        val official = BarkPushClient.parseFullPushUrl("https://api.day.app/MyOfficialKey/")
        assertEquals("https://api.day.app", official.serverUrl)
        assertEquals("MyOfficialKey", official.deviceKey)

        val selfHostedWithSubpath = BarkPushClient.parseFullPushUrl(
            "https://example.com:8443/prefix/bark/MyDeviceKey123/",
        )
        assertEquals("https://example.com:8443/prefix/bark", selfHostedWithSubpath.serverUrl)
        assertEquals("MyDeviceKey123", selfHostedWithSubpath.deviceKey)
    }

    @Test
    fun requiresNewKeyWhenServerChangesAndRejectsConflictingInputs() {
        // Same server keeps existing key when deviceKey omitted
        val kept = BarkPushClient.resolveEndpointAndKey(
            rawServerUrl = "https://example.com/bark",
            rawDeviceKey = null,
            rawFullUrl = null,
            existingServerUrl = "https://example.com/bark/",
            existingKey = "StoredKey123",
        )
        assertEquals("https://example.com/bark", kept.serverUrl)
        assertEquals("StoredKey123", kept.deviceKey)

        // Changing server without providing a new key MUST fail (never send old key to new server)
        assertThrows(IllegalArgumentException::class.java) {
            BarkPushClient.resolveEndpointAndKey(
                rawServerUrl = "https://other.example.com",
                rawDeviceKey = null,
                rawFullUrl = null,
                existingServerUrl = "https://example.com/bark",
                existingKey = "StoredKey123",
            )
        }

        // Changing server WITH a new key succeeds
        val rotated = BarkPushClient.resolveEndpointAndKey(
            rawServerUrl = "https://other.example.com",
            rawDeviceKey = "NewKey456",
            rawFullUrl = null,
            existingServerUrl = "https://example.com/bark",
            existingKey = "StoredKey123",
        )
        assertEquals("https://other.example.com", rotated.serverUrl)
        assertEquals("NewKey456", rotated.deviceKey)

        // Conflicting fullUrl + manual key is rejected
        assertThrows(IllegalArgumentException::class.java) {
            BarkPushClient.resolveEndpointAndKey(
                rawServerUrl = null,
                rawDeviceKey = "ManualKey",
                rawFullUrl = "https://api.day.app/FullUrlKey",
                existingServerUrl = null,
                existingKey = null,
            )
        }
    }

    @Test
    fun rejectsMalformedOrMissingDeviceKeys() {
        listOf("", "   ", "bad key", "bad/key", "push", "a?b").forEach { key ->
            assertThrows(IllegalArgumentException::class.java) {
                BarkPushClient.normalizeDeviceKey(key)
            }
        }
        assertThrows(IllegalArgumentException::class.java) {
            BarkPushClient.resolveEndpointAndKey("https://api.day.app", null, null, null, null)
        }
    }

    @Test
    fun buildsJsonPayloadWithOtpAutoCopyAndCallParameters() {
        val otpPayload = BarkPushClient.buildPayload(
            deviceKey = "KeyABC",
            title = "🔑 验证码 888666 · Bank",
            body = "您的验证码为 888666",
            subtitle = "[SIM 1 · ClubSim]",
            group = "eSIM-Matrix · ClubSim",
            level = "timeSensitive",
            copy = "888666",
            autoCopy = true,
            call = false,
        )
        assertEquals("KeyABC", otpPayload.getString("device_key"))
        assertEquals("888666", otpPayload.getString("copy"))
        assertEquals("1", otpPayload.getString("autoCopy"))
        assertEquals("timeSensitive", otpPayload.getString("level"))
        assertEquals("1", otpPayload.getString("isArchive"))
        assertFalse(otpPayload.has("call"))

        val callPayload = BarkPushClient.buildPayload(
            deviceKey = "KeyABC",
            title = "📞 来电提醒：+85212345678",
            body = "收到呼入电话振铃提醒",
            level = "timeSensitive",
            copy = "+85212345678",
            autoCopy = false,
            call = true,
        )
        assertEquals("1", callPayload.getString("call"))
        assertEquals("+85212345678", callPayload.getString("copy"))
        assertFalse(callPayload.has("autoCopy"))
    }

    @Test
    fun strictlyValidatesBarkJsonReceiptsAndRetryability() {
        assertNull(BarkPushClient.evaluateResponse(200, """{"code":200,"message":"success"}"""))
        assertEquals("bark_invalid_response", BarkPushClient.evaluateResponse(200, ""))
        assertEquals("bark_invalid_response", BarkPushClient.evaluateResponse(200, "<html>OK</html>"))
        assertEquals("bark_invalid_response", BarkPushClient.evaluateResponse(200, """{"message":"ok"}"""))
        assertEquals("bark_invalid_response", BarkPushClient.evaluateResponse(200, """{"code":"200"}"""))
        assertEquals("bark_api_400", BarkPushClient.evaluateResponse(200, """{"code":400,"message":"bad key"}"""))
        assertEquals("http_400", BarkPushClient.evaluateResponse(400, """{"code":400}"""))
        assertEquals("http_502", BarkPushClient.evaluateResponse(502, "Bad Gateway"))

        // Permanent client errors are non-retryable; 408/429/5xx/network are retryable
        assertTrue(BarkPushClient.isNonRetryableError("http_400"))
        assertTrue(BarkPushClient.isNonRetryableError("bark_api_400"))
        assertFalse(BarkPushClient.isNonRetryableError("http_408"))
        assertFalse(BarkPushClient.isNonRetryableError("http_429"))
        assertFalse(BarkPushClient.isNonRetryableError("bark_api_429"))
        assertFalse(BarkPushClient.isNonRetryableError("http_502"))
        assertFalse(BarkPushClient.isNonRetryableError("network_error"))
        assertFalse(BarkPushClient.isNonRetryableError("bark_invalid_response"))
    }

    @Test
    fun validatesChunkedAndContentLengthPlainHttpFraming() {
        val json = """{"code":200,"message":"成功"}"""
        val bytes = json.toByteArray(StandardCharsets.UTF_8)
        val completeChunked = "${bytes.size.toString(16)}\r\n".toByteArray(StandardCharsets.US_ASCII) +
            bytes +
            "\r\n0\r\n\r\n".toByteArray(StandardCharsets.US_ASCII)
        val decoded = BarkPushClient.decodeChunkedBytes(completeChunked)
        assertNotNull(decoded)
        assertEquals(json, String(decoded!!, StandardCharsets.UTF_8))

        // Truncated chunked stream without 0\r\n\r\n must be rejected
        val truncatedChunked = "${bytes.size.toString(16)}\r\n".toByteArray(StandardCharsets.US_ASCII) +
            bytes +
            "\r\n".toByteArray(StandardCharsets.US_ASCII)
        assertNull(BarkPushClient.decodeChunkedBytes(truncatedChunked))

        // Content-Length mismatch must report bark_incomplete_response
        val truncatedResp = "HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\n{\"code\":200}"
        val (_, _, err) = BarkPushClient.parsePlainHttpResponse(
            ByteArrayInputStream(truncatedResp.toByteArray(StandardCharsets.UTF_8)),
        )
        assertEquals("bark_incomplete_response", err)
    }

    @Test
    fun truncatesWithoutBreakingSurrogatePairs() {
        val text = "A".repeat(10) + "😀" + "B".repeat(5)
        val truncated = BarkPushClient.truncateSafely(text, 11)
        assertEquals("A".repeat(10), truncated)
        assertFalse(truncated.any { Character.isSurrogate(it) })
    }
}
