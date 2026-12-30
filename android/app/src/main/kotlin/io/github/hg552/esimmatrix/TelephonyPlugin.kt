package io.github.hg552.esimmatrix

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.telephony.IccOpenLogicalChannelResponse
import android.telephony.TelephonyManager
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Method

private fun ByteArray.toHex(): String =
        joinToString(separator = "") { eachByte -> "%02X".format(eachByte) }

private fun hexStringToByteArray(hex: String): ByteArray {
    val cleanHex = hex.replace(" ", "").replace("\n", "")
    require(cleanHex.length % 2 == 0) { "Hex string must have an even length" }
    return ByteArray(cleanHex.length / 2) { i ->
        val index = i * 2
        cleanHex.substring(index, index + 2).toInt(16).toByte()
    }
}

class TelephonyPlugin : FlutterPlugin, MethodCallHandler, ActivityAware {
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var eventSink: EventChannel.EventSink? = null
    private var context: Context? = null
    private var telephonyManager: TelephonyManager? = null
    // The receiver is registered against the application context in
    // onAttachedToEngine; keep that reference separate so detaching an activity
    // (which nulls `context`) cannot leak the receiver.
    private var receiverContext: Context? = null

    // Isolated per-slot & metadata executors with bounded Binder timeouts so a
    // wedged RIL APDU call on one slot can never deadlock listSlots or the other slot.
    private var slotExecutor: TelephonySlotExecutor? = null

    private val simStateReceiver =
            object : BroadcastReceiver() {
                override fun onReceive(context: Context?, intent: Intent?) {
                    if (intent?.action == "android.intent.action.SIM_STATE_CHANGED" ||
                                    intent?.action ==
                                            "android.telephony.action.SIM_CARD_STATE_CHANGED" ||
                                    intent?.action ==
                                            "android.telephony.action.SIM_APPLICATION_STATE_CHANGED"
                    ) {
                        val state = intent.getStringExtra("ss") ?: "UNKNOWN"
                        Log.d(TAG, "SIM state changed event: ${intent.action}, state: $state")
                        Handler(Looper.getMainLooper()).post {
                            eventSink?.success(
                                    mapOf(
                                            "type" to "sim_state_changed",
                                            "state" to state,
                                            "action" to intent.action
                                    )
                            )
                        }
                    }
                }
            }

    companion object {
        private const val TAG = "TelephonyPlugin"
        private const val CHANNEL_NAME = "ee.nekoko.telephony_plugin"
        private const val EVENT_CHANNEL_NAME = "ee.nekoko.telephony_plugin/event"
        private const val META_TIMEOUT_MS = 6_000L
        private const val OPEN_TIMEOUT_MS = 12_000L
        private const val TRANSMIT_TIMEOUT_MS = 12_000L
        private const val CLOSE_TIMEOUT_MS = 6_000L
        private const val CLEANUP_TIMEOUT_MS = 10_000L
        private const val CLEANUP_LOOP_BUDGET_NS = 6_000_000_000L
        private const val TERMINAL_CAP_TIMEOUT_MS = 8_000L

        // Hidden APIs via reflection
        private val getUiccCardsInfo: Method? by lazy {
            try {
                TelephonyManager::class.java.getMethod("getUiccCardsInfo")
            } catch (e: Exception) {
                null
            }
        }

        private val iccOpenLogicalChannelBySlot: Method? by lazy {
            try {
                TelephonyManager::class.java.getMethod(
                        "iccOpenLogicalChannelBySlot",
                        Int::class.java,
                        String::class.java,
                        Int::class.java
                )
            } catch (e: Exception) {
                null
            }
        }

        private val iccOpenLogicalChannelByPort: Method? by lazy {
            val tmClass = TelephonyManager::class.java
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    tmClass.getMethod(
                            "iccOpenLogicalChannelByPort",
                            Int::class.java,
                            Int::class.java,
                            String::class.java,
                            Int::class.java
                    )
                } else {
                    tmClass.getMethod(
                            "iccOpenLogicalChannelByPort",
                            Int::class.java,
                            String::class.java,
                            Int::class.java
                    )
                }
            } catch (e: Exception) {
                null
            }
        }

        private val iccCloseLogicalChannelBySlot: Method? by lazy {
            try {
                TelephonyManager::class.java.getMethod(
                        "iccCloseLogicalChannelBySlot",
                        Int::class.java,
                        Int::class.java
                )
            } catch (e: Exception) {
                null
            }
        }

        private val iccCloseLogicalChannelByPort: Method? by lazy {
            val tmClass = TelephonyManager::class.java
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    tmClass.getMethod(
                            "iccCloseLogicalChannelByPort",
                            Int::class.java,
                            Int::class.java,
                            Int::class.java
                    )
                } else {
                    tmClass.getMethod(
                            "iccCloseLogicalChannelByPort",
                            Int::class.java,
                            Int::class.java
                    )
                }
            } catch (e: Exception) {
                null
            }
        }

        private val iccTransmitApduLogicalChannelBySlot: Method? by lazy {
            try {
                TelephonyManager::class.java.getMethod(
                        "iccTransmitApduLogicalChannelBySlot",
                        Int::class.java,
                        Int::class.java,
                        Int::class.java,
                        Int::class.java,
                        Int::class.java,
                        Int::class.java,
                        Int::class.java,
                        String::class.java
                )
            } catch (e: Exception) {
                null
            }
        }

        private val iccTransmitApduLogicalChannelByPort: Method? by lazy {
            val tmClass = TelephonyManager::class.java
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    tmClass.getMethod(
                            "iccTransmitApduLogicalChannelByPort",
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            String::class.java
                    )
                } else {
                    tmClass.getMethod(
                            "iccTransmitApduLogicalChannelByPort",
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            String::class.java
                    )
                }
            } catch (e: Exception) {
                null
            }
        }

        private val iccTransmitApduBasicChannelBySlot: Method? by lazy {
            try {
                TelephonyManager::class.java.getMethod(
                        "iccTransmitApduBasicChannelBySlot",
                        Int::class.java,
                        Int::class.java,
                        Int::class.java,
                        Int::class.java,
                        Int::class.java,
                        Int::class.java,
                        String::class.java
                )
            } catch (e: Exception) {
                null
            }
        }

        private val iccTransmitApduBasicChannelByPort: Method? by lazy {
            val tmClass = TelephonyManager::class.java
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    tmClass.getMethod(
                            "iccTransmitApduBasicChannelByPort",
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            String::class.java
                    )
                } else {
                    tmClass.getMethod(
                            "iccTransmitApduBasicChannelByPort",
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            Int::class.java,
                            String::class.java
                    )
                }
            } catch (e: Exception) {
                null
            }
        }
    }

    private fun iccOpenLogicalChannel(
            tm: TelephonyManager,
            slotIndex: Int,
            portIndex: Int,
            aid: String?,
            p2: Int
    ): IccOpenLogicalChannelResponse {
        return if (iccOpenLogicalChannelByPort != null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                iccOpenLogicalChannelByPort!!.invoke(tm, slotIndex, portIndex, aid, p2) as
                        IccOpenLogicalChannelResponse
            } else {
                iccOpenLogicalChannelByPort!!.invoke(tm, portIndex, aid, p2) as
                        IccOpenLogicalChannelResponse
            }
        } else if (iccOpenLogicalChannelBySlot != null) {
            iccOpenLogicalChannelBySlot!!.invoke(tm, slotIndex, aid, p2) as
                    IccOpenLogicalChannelResponse
        } else {
            throw Exception("Logical channel APIs not available")
        }
    }

    private fun iccCloseLogicalChannel(
            tm: TelephonyManager,
            slotIndex: Int,
            portIndex: Int,
            channel: Int
    ) {
        if (iccCloseLogicalChannelByPort != null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                iccCloseLogicalChannelByPort!!.invoke(tm, slotIndex, portIndex, channel)
            } else {
                iccCloseLogicalChannelByPort!!.invoke(tm, portIndex, channel)
            }
        } else if (iccCloseLogicalChannelBySlot != null) {
            iccCloseLogicalChannelBySlot!!.invoke(tm, slotIndex, channel)
        } else {
            throw Exception("Logical channel APIs not available")
        }
    }

    private fun iccTransmitApduLogicalChannel(
            tm: TelephonyManager,
            slotIndex: Int,
            portIndex: Int,
            channel: Int,
            cla: Int,
            ins: Int,
            p1: Int,
            p2: Int,
            p3: Int,
            data: String?
    ): String? {
        return if (iccTransmitApduLogicalChannelByPort != null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                iccTransmitApduLogicalChannelByPort!!.invoke(
                        tm,
                        slotIndex,
                        portIndex,
                        channel,
                        cla,
                        ins,
                        p1,
                        p2,
                        p3,
                        data
                ) as
                        String?
            } else {
                iccTransmitApduLogicalChannelByPort!!.invoke(
                        tm,
                        portIndex,
                        channel,
                        cla,
                        ins,
                        p1,
                        p2,
                        p3,
                        data
                ) as
                        String?
            }
        } else if (iccTransmitApduLogicalChannelBySlot != null) {
            iccTransmitApduLogicalChannelBySlot!!.invoke(
                    tm,
                    slotIndex,
                    channel,
                    cla,
                    ins,
                    p1,
                    p2,
                    p3,
                    data
            ) as
                    String?
        } else {
            throw Exception("Logical channel APIs not available")
        }
    }

    private fun iccTransmitApduBasicChannel(
            tm: TelephonyManager,
            slotIndex: Int,
            portIndex: Int,
            cla: Int,
            ins: Int,
            p1: Int,
            p2: Int,
            p3: Int,
            data: String?
    ): String? {
        return if (iccTransmitApduBasicChannelByPort != null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                iccTransmitApduBasicChannelByPort!!.invoke(
                        tm,
                        slotIndex,
                        portIndex,
                        cla,
                        ins,
                        p1,
                        p2,
                        p3,
                        data
                ) as
                        String?
            } else {
                iccTransmitApduBasicChannelByPort!!.invoke(
                        tm,
                        portIndex,
                        cla,
                        ins,
                        p1,
                        p2,
                        p3,
                        data
                ) as
                        String?
            }
        } else if (iccTransmitApduBasicChannelBySlot != null) {
            iccTransmitApduBasicChannelBySlot!!.invoke(tm, slotIndex, cla, ins, p1, p2, p3, data) as
                    String?
        } else {
            throw Exception("Basic channel APIs not available")
        }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel = MethodChannel(binding.binaryMessenger, CHANNEL_NAME)
        methodChannel?.setMethodCallHandler(this)

        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL_NAME)
        eventChannel?.setStreamHandler(
                object : EventChannel.StreamHandler {
                    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                        eventSink = events
                    }
                    override fun onCancel(arguments: Any?) {
                        eventSink = null
                    }
                }
        )

        context = binding.applicationContext
        receiverContext = binding.applicationContext
        // The headless engine (background gateway / SMS service) never attaches
        // an activity, so the handler thread and TelephonyManager have to exist
        // from engine attach time; otherwise every call was silently dropped.
        telephonyManager =
                binding.applicationContext.getSystemService(Context.TELEPHONY_SERVICE) as?
                        TelephonyManager
        startBackgroundThread()
        val filter = IntentFilter("android.intent.action.SIM_STATE_CHANGED")
        filter.addAction("android.telephony.action.SIM_CARD_STATE_CHANGED")
        filter.addAction("android.telephony.action.SIM_APPLICATION_STATE_CHANGED")
        context?.registerReceiver(simStateReceiver, filter)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        eventChannel?.setStreamHandler(null)
        eventChannel = null
        eventSink = null

        try {
            receiverContext?.unregisterReceiver(simStateReceiver)
        } catch (e: Exception) {
            // Likely not registered
        }
        receiverContext = null
        context = null
        telephonyManager = null

        stopBackgroundThread()
    }

    private fun startBackgroundThread() {
        if (slotExecutor == null) {
            slotExecutor = TelephonySlotExecutor()
        }
    }

    private fun stopBackgroundThread() {
        slotExecutor?.shutdown()
        slotExecutor = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        context = binding.activity.applicationContext
        telephonyManager = context?.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
        startBackgroundThread()
    }

    override fun onDetachedFromActivityForConfigChanges() {}
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        context = binding.activity.applicationContext
        telephonyManager = context?.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
    }

    override fun onDetachedFromActivity() {
        // Everything this plugin needs is engine-scoped. Activity detachment
        // happens on navigation and on rotation; tearing the handler thread down
        // here disabled telephony for the headless gateway afterwards.
        context = context ?: receiverContext
        telephonyManager =
                telephonyManager
                        ?: (context?.getSystemService(Context.TELEPHONY_SERVICE) as?
                                TelephonyManager)
    }

    private fun finishWithError(result: Result, defaultCode: String, error: Throwable) {
        val root = error.rootCause()
        if (root is TelephonySlotTimeoutException) {
            Log.e(TAG, "Telephony Binder timeout: ${root.message}")
            runOnUiThread { result.error("TIMEOUT", root.message, null) }
        } else {
            runOnUiThread {
                result.error(defaultCode, root.readableMessage(), root.stackTraceToString())
            }
        }
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        val exec =
                slotExecutor
                        ?: run {
                            result.error("ERROR", "Background executor not available", null)
                            return
                        }
        val slotIndex = call.argument<Int>("slotIndex") ?: 0
        when (call.method) {
            "hasPrivilegedPermission" ->
                    exec.runMetadata(
                            timeoutMs = META_TIMEOUT_MS,
                            action = { computeHasPrivilegedPermission() },
                            onSuccess = { v -> runOnUiThread { result.success(v) } },
                            onError = { e -> finishWithError(result, "NOT_AVAILABLE", e) },
                    )
            "listSlots" ->
                    exec.runMetadata(
                            timeoutMs = META_TIMEOUT_MS,
                            action = { computeListSlots() },
                            onSuccess = { v -> runOnUiThread { result.success(v) } },
                            onError = { e -> finishWithError(result, "NOT_AVAILABLE", e) },
                    )
            "openChannel" ->
                    exec.runOnSlot(
                            slotIndex = slotIndex,
                            timeoutMs = OPEN_TIMEOUT_MS,
                            action = { performOpenChannel(call) },
                            onSuccess = { v -> runOnUiThread { result.success(v) } },
                            onError = { e -> finishWithError(result, "OPEN_FAILED", e) },
                    )
            "closeChannel" ->
                    exec.runOnSlot(
                            slotIndex = slotIndex,
                            timeoutMs = CLOSE_TIMEOUT_MS,
                            action = { performCloseChannel(call) },
                            onSuccess = { v -> runOnUiThread { result.success(v) } },
                            onError = { e -> finishWithError(result, "CLOSE_FAILED", e) },
                    )
            "cleanupAllChannels" ->
                    exec.runOnSlot(
                            slotIndex = slotIndex,
                            timeoutMs = CLEANUP_TIMEOUT_MS,
                            action = { performCleanupAllChannels(call) },
                            onSuccess = { v -> runOnUiThread { result.success(v) } },
                            onError = { e -> finishWithError(result, "CLEANUP_FAILED", e) },
                    )
            "transmit" ->
                    exec.runOnSlot(
                            slotIndex = slotIndex,
                            timeoutMs = TRANSMIT_TIMEOUT_MS,
                            action = { performTransmit(call) },
                            onSuccess = { v -> runOnUiThread { result.success(v) } },
                            onError = { e -> finishWithError(result, "TRANSMIT_FAILED", e) },
                    )
            "sendTerminalCapabilities" ->
                    exec.runOnSlot(
                            slotIndex = slotIndex,
                            timeoutMs = TERMINAL_CAP_TIMEOUT_MS,
                            action = { performSendTerminalCapabilities(call) },
                            onSuccess = { v -> runOnUiThread { result.success(v) } },
                            onError = { e -> finishWithError(result, "ERROR", e) },
                    )
            else -> runOnUiThread { result.notImplemented() }
        }
    }

    private fun computeHasPrivilegedPermission(): Boolean {
        if (telephonyManager == null) {
            throw IllegalStateException("TelephonyManager not available")
        }
        return try {
            context?.checkSelfPermission("android.permission.MODIFY_PHONE_STATE") ==
                    android.content.pm.PackageManager.PERMISSION_GRANTED
        } catch (e: Exception) {
            false
        }
    }

    private fun runOnUiThread(action: () -> Unit) {
        android.os.Handler(android.os.Looper.getMainLooper()).post(action)
    }

    private fun computeListSlots(): List<Map<String, Any>> {
        val tm = telephonyManager ?: throw IllegalStateException("TelephonyManager not available")

        val slots = mutableListOf<Map<String, Any>>()

        // Try getUiccCardsInfo (System API)
        if (getUiccCardsInfo != null) {
            try {
                val cardsInfo = getUiccCardsInfo!!.invoke(tm) as? List<*>
                cardsInfo?.forEach { card ->
                    if (card == null) return@forEach
                    val cardMap = mutableMapOf<String, Any>()
                    var slotIndex = -1

                    // Use reflection to get properties of UiccCardInfo
                    try {
                        val cardClass = card.javaClass

                        slotIndex =
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                                    try {
                                        cardClass.getMethod("getPhysicalSlotIndex").invoke(card) as?
                                                Int
                                                ?: -1
                                    } catch (e: Exception) {
                                        try {
                                            cardClass.getMethod("getSlotIndex").invoke(card) as? Int
                                                    ?: -1
                                        } catch (e2: Exception) {
                                            -1
                                        }
                                    }
                                } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                    try {
                                        cardClass.getMethod("getSlotIndex").invoke(card) as? Int
                                                ?: -1
                                    } catch (e: Exception) {
                                        -1
                                    }
                                } else {
                                    -1
                                }

                        if (slotIndex == -1) {
                            Log.d(
                                    TAG,
                                    "Skipping card with invalid slot index (likely inactive eSIM)"
                            )
                            return@forEach
                        }

                        val isEuiccVal =
                                try {
                                    val isEuiccMethod = cardClass.getMethod("isEuicc")
                                    isEuiccMethod.invoke(card) as? Boolean ?: false
                                } catch (e: Exception) {
                                    false
                                }

                        val cardIdVal =
                                try {
                                    val getCardId = cardClass.getMethod("getCardId")
                                    getCardId.invoke(card)
                                } catch (e: Exception) {
                                    null
                                }

                        val isRemovableVal =
                                try {
                                    val getIsRemovable = cardClass.getMethod("isRemovable")
                                    getIsRemovable.invoke(card) as? Boolean ?: true
                                } catch (e: Exception) {
                                    true
                                }

                        cardMap["slotIndex"] = slotIndex
                        cardMap["isEuicc"] = isEuiccVal
                        cardMap["cardId"] = cardIdVal ?: ""
                        cardMap["isRemovable"] = isRemovableVal
                    } catch (e: Exception) {
                        Log.w(TAG, "Dynamic access failed for card: ${e.message}")
                    }

                    // Handle ports (Tiramisu+)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        try {
                            val getPorts = card.javaClass.getMethod("getPorts")
                            val ports = getPorts.invoke(card) as? Collection<*>
                            val portList = mutableListOf<Map<String, Any>>()
                            ports?.forEach { port ->
                                if (port == null) return@forEach
                                try {
                                    val portMap = mutableMapOf<String, Any>()
                                    val portClass = port.javaClass
                                    val getPortIndex = portClass.getMethod("getPortIndex")
                                    val getLogicalSlotIndex =
                                            portClass.getMethod("getLogicalSlotIndex")
                                    portMap["portIndex"] = getPortIndex.invoke(port) as? Int ?: 0
                                    portMap["logicalSlotIndex"] =
                                            getLogicalSlotIndex.invoke(port) as? Int ?: 0
                                    portList.add(portMap)
                                } catch (e: Exception) {
                                    Log.w(TAG, "Failed to get port info: ${e.message}")
                                }
                            }
                            cardMap["ports"] = portList
                        } catch (e: Exception) {
                            // Fallback for non-MEP or older
                            cardMap["ports"] =
                                    listOf(mapOf("portIndex" to 0, "logicalSlotIndex" to slotIndex))
                        }
                    } else {
                        cardMap["ports"] =
                                listOf(mapOf("portIndex" to 0, "logicalSlotIndex" to slotIndex))
                    }

                    // Add generic sim state
                    try {
                        cardMap["simState"] = tm.getSimState(slotIndex)
                    } catch (e: Exception) {
                        cardMap["simState"] = 0 // UNKNOWN
                    }

                    slots.add(cardMap)
                }
            } catch (e: Exception) {
                Log.w(TAG, "Failed to getUiccCardsInfo: ${e.message}")
            }
        }

        // Fallback to active count if nothing found
        if (slots.isEmpty()) {
            val count =
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) tm.activeModemCount else 1
            for (i in 0 until count) {
                val state =
                        try {
                            tm.getSimState(i)
                        } catch (e: Exception) {
                            0
                        }
                slots.add(
                        mapOf(
                                "slotIndex" to i,
                                "isEuicc" to true,
                                "ports" to listOf(mapOf("portIndex" to 0, "logicalSlotIndex" to i)),
                                "simState" to state
                        )
                )
            }
        }

        return slots
    }

    private fun performOpenChannel(call: MethodCall): Map<String, Any?> {
        val tm = telephonyManager ?: throw IllegalStateException("TelephonyManager not available")
        val slotIndex = call.argument<Int>("slotIndex") ?: 0
        val portIndex = call.argument<Int>("portIndex") ?: 0
        val aid = call.argument<String>("aid") ?: ""

        // SGP.22: Send Terminal Capabilities on basic channel before opening logical channel
        try {
            Log.d(
                    TAG,
                    "Sending Terminal Capabilities on basic channel (Slot $slotIndex Port $portIndex)..."
            )
            iccTransmitApduBasicChannel(
                    tm,
                    slotIndex,
                    portIndex,
                    0x80,
                    0xAA,
                    0x00,
                    0x00,
                    0x0A,
                    "A9088100820101830107"
            )
        } catch (e: Exception) {
            Log.w(TAG, "Failed to send Terminal Capabilities on BASIC channel: ${e.message}")
        }

        val response = iccOpenLogicalChannel(tm, slotIndex, portIndex, aid, 0)
        if (response.status == IccOpenLogicalChannelResponse.STATUS_NO_ERROR) {
            return mapOf(
                    "channel" to response.channel,
                    "selectResponse" to response.selectResponse?.toHex()
            )
        }
        throw IllegalStateException("Status: ${response.status}")
    }

    private fun performCloseChannel(call: MethodCall): Boolean {
        val tm = telephonyManager ?: throw IllegalStateException("TelephonyManager not available")
        val slotIndex = call.argument<Int>("slotIndex") ?: 0
        val portIndex = call.argument<Int>("portIndex") ?: 0
        val channel = call.argument<Int>("channel") ?: -1

        iccCloseLogicalChannel(tm, slotIndex, portIndex, channel)
        return true
    }

    private fun performCleanupAllChannels(call: MethodCall): Boolean {
        val tm = telephonyManager ?: throw IllegalStateException("TelephonyManager not available")
        val slotIndex = call.argument<Int>("slotIndex") ?: 0
        val portIndex = call.argument<Int>("portIndex") ?: 0
        val startNs = System.nanoTime()

        // Attempt to close all possible logical channels (1..19), bounded by a wall-clock budget.
        for (channel in 1..19) {
            if (System.nanoTime() - startNs > CLEANUP_LOOP_BUDGET_NS) {
                Log.w(
                        TAG,
                        "cleanupAllChannels budget exceeded on slot $slotIndex at channel $channel; stopping early"
                )
                break
            }
            try {
                iccCloseLogicalChannel(tm, slotIndex, portIndex, channel)
            } catch (e: Exception) {
                // Ignore errors for individual channels (likely not open)
            }
        }
        return true
    }

    private fun performTransmit(call: MethodCall): String? {
        val tm = telephonyManager ?: throw IllegalStateException("TelephonyManager not available")
        val slotIndex = call.argument<Int>("slotIndex") ?: 0
        val portIndex = call.argument<Int>("portIndex") ?: 0
        val channel = call.argument<Int>("channel") ?: -1
        val apdu = call.argument<String>("apdu") ?: ""

        val tx = hexStringToByteArray(apdu)
        if (tx.size < 4) throw Exception("APDU too short")

        val cla = tx[0].toUByte().toInt()
        val ins = tx[1].toUByte().toInt()
        val p1 = tx[2].toUByte().toInt()
        val p2 = tx[3].toUByte().toInt()
        var p3 = 0
        var data: String? = null

        if (tx.size > 4) {
            p3 = tx[4].toUByte().toInt()
            if (tx.size > 5) {
                // Case 4 APDUs carry Lc, the data, then a trailing Le. Slicing to
                // tx.size kept the Le byte inside the data and the RIL layer
                // rejected the APDU because Lc no longer matched the payload.
                val dataEnd = 5 + p3
                if (p3 > 0 && tx.size >= dataEnd) {
                    data = tx.sliceArray(5 until dataEnd).toHex()
                } else {
                    data = tx.sliceArray(5 until tx.size).toHex()
                }
            }
        }

        return if (channel == 0) {
            iccTransmitApduBasicChannel(
                    tm,
                    slotIndex,
                    portIndex,
                    cla,
                    ins,
                    p1,
                    p2,
                    p3,
                    data
            )
        } else {
            iccTransmitApduLogicalChannel(
                    tm,
                    slotIndex,
                    portIndex,
                    channel,
                    cla,
                    ins,
                    p1,
                    p2,
                    p3,
                    data
            )
        }
    }

    private fun performSendTerminalCapabilities(call: MethodCall): String? {
        val tm = telephonyManager ?: throw IllegalStateException("TelephonyManager not available")
        val slotIndex = call.argument<Int>("slotIndex") ?: 0
        val portIndex = call.argument<Int>("portIndex") ?: 0

        return iccTransmitApduBasicChannel(
                tm,
                slotIndex,
                portIndex,
                0x80,
                0xAA,
                0x00,
                0x00,
                0x0A,
                "A9088100820101830107"
        )
    }

    private fun Throwable.rootCause(): Throwable {
        return if (this is InvocationTargetException && targetException != null) {
            targetException.rootCause()
        } else {
            cause?.takeIf { it !== this }?.rootCause() ?: this
        }
    }

    private fun Throwable.readableMessage(): String {
        val message = message
        return if (message.isNullOrBlank()) {
            this::class.java.name
        } else {
            "${this::class.java.name}: $message"
        }
    }
}
