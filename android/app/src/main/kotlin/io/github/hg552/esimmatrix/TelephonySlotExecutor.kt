package io.github.hg552.esimmatrix

import java.util.concurrent.Callable
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutionException
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.ThreadFactory
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

class TelephonySlotTimeoutException(
        val slotIndex: Int,
        val wedgedCount: Int,
        message: String,
) : Exception(message)

/**
 * Isolates Android TelephonyManager Binder calls so a single wedged RIL APDU call
 * in `com.android.phone` can never deadlock reader discovery or the other SIM slot.
 *
 * - Metadata queries (`hasPrivilegedPermission`, `listSlots`) run on a dedicated pool.
 * - APDU / channel operations are serialized per `slotIndex` on per-slot single-thread workers.
 * - Every call runs with a bounded timeout; if a worker wedges in Binder IPC, that worker is
 *   abandoned and replaced (up to [maxWedgedWorkersPerSlot]) while the caller receives a prompt
 *   [TelephonySlotTimeoutException] instead of hanging indefinitely.
 */
class TelephonySlotExecutor(
        private val maxWedgedWorkersPerSlot: Int = DEFAULT_MAX_WEDGED_WORKERS_PER_SLOT,
) {
    companion object {
        const val DEFAULT_MAX_WEDGED_WORKERS_PER_SLOT = 6
    }

    private class SlotWorker(
            val generation: Int,
            val executor: ExecutorService,
    )

    private val lock = Any()
    private val closed = AtomicBoolean(false)
    private val workerSeq = AtomicInteger(0)
    private val dispatchSeq = AtomicInteger(0)
    private val metaSeq = AtomicInteger(0)

    private val slotWorkers = HashMap<Int, SlotWorker>()
    private val slotWedgedCounts = ConcurrentHashMap<Int, AtomicInteger>()

    private val metaExecutor: ExecutorService =
            Executors.newFixedThreadPool(2, daemonFactory("TelephonyMeta", metaSeq))

    private val dispatchExecutor: ExecutorService =
            Executors.newCachedThreadPool(daemonFactory("TelephonyWatchdog", dispatchSeq))

    fun <T> runMetadata(
            timeoutMs: Long,
            action: () -> T,
            onSuccess: (T) -> Unit,
            onError: (Throwable) -> Unit,
    ) {
        if (closed.get()) {
            onError(IllegalStateException("TelephonySlotExecutor is shut down"))
            return
        }
        try {
            dispatchExecutor.execute {
                val future =
                        try {
                            metaExecutor.submit(Callable { action() })
                        } catch (e: Throwable) {
                            onError(e)
                            return@execute
                        }
                try {
                    val value = future.get(timeoutMs, TimeUnit.MILLISECONDS)
                    onSuccess(value)
                } catch (_: TimeoutException) {
                    future.cancel(true)
                    onError(
                            TelephonySlotTimeoutException(
                                    slotIndex = -1,
                                    wedgedCount = 0,
                                    message =
                                            "Telephony metadata query timed out after ${timeoutMs}ms",
                            )
                    )
                } catch (e: ExecutionException) {
                    onError(e.cause ?: e)
                } catch (e: Throwable) {
                    onError(e)
                }
            }
        } catch (e: Throwable) {
            onError(e)
        }
    }

    fun <T> runOnSlot(
            slotIndex: Int,
            timeoutMs: Long,
            action: () -> T,
            onSuccess: (T) -> Unit,
            onError: (Throwable) -> Unit,
    ) {
        if (closed.get()) {
            onError(IllegalStateException("TelephonySlotExecutor is shut down"))
            return
        }
        val wedgedCounter = slotWedgedCounts.computeIfAbsent(slotIndex) { AtomicInteger(0) }
        val currentWedged = wedgedCounter.get()
        if (currentWedged >= maxWedgedWorkersPerSlot) {
            onError(
                    TelephonySlotTimeoutException(
                            slotIndex = slotIndex,
                            wedgedCount = currentWedged,
                            message =
                                    "SIM slot ${slotIndex + 1} hit $currentWedged consecutive RIL binder timeouts; " +
                                            "reboot the device to reset the modem telephony service",
                    )
            )
            return
        }

        try {
            dispatchExecutor.execute {
                val submitted =
                        synchronized(lock) {
                            if (closed.get()) {
                                null
                            } else {
                                val worker = getOrCreateSlotWorkerLocked(slotIndex)
                                Pair(worker, worker.executor.submit(Callable { action() }))
                            }
                        }
                if (submitted == null) {
                    onError(IllegalStateException("TelephonySlotExecutor is shut down"))
                    return@execute
                }
                val (worker, future) = submitted

                try {
                    val value = future.get(timeoutMs, TimeUnit.MILLISECONDS)
                    onSuccess(value)
                } catch (_: TimeoutException) {
                    future.cancel(true)
                    val totalWedged = retireWedgedWorker(slotIndex, worker)
                    onError(
                            TelephonySlotTimeoutException(
                                    slotIndex = slotIndex,
                                    wedgedCount = totalWedged,
                                    message =
                                            "SIM slot ${slotIndex + 1} APDU/Binder call timed out after ${timeoutMs}ms " +
                                                    "(modem/RIL did not answer; worker replaced #$totalWedged)",
                            )
                    )
                } catch (e: ExecutionException) {
                    onError(e.cause ?: e)
                } catch (e: Throwable) {
                    onError(e)
                }
            }
        } catch (e: Throwable) {
            onError(e)
        }
    }

    fun wedgedWorkerCount(slotIndex: Int): Int = slotWedgedCounts[slotIndex]?.get() ?: 0

    fun shutdown() {
        val workersToStop: List<SlotWorker>
        synchronized(lock) {
            if (!closed.compareAndSet(false, true)) return
            workersToStop = slotWorkers.values.toList()
            slotWorkers.clear()
        }
        metaExecutor.shutdownNow()
        dispatchExecutor.shutdownNow()
        for (w in workersToStop) {
            w.executor.shutdownNow()
        }
    }

    private fun getOrCreateSlotWorkerLocked(slotIndex: Int): SlotWorker {
        val existing = slotWorkers[slotIndex]
        if (existing != null && !existing.executor.isShutdown) {
            return existing
        }
        val created = createSlotWorker(slotIndex)
        slotWorkers[slotIndex] = created
        return created
    }

    private fun retireWedgedWorker(slotIndex: Int, wedged: SlotWorker): Int {
        val counter = slotWedgedCounts.computeIfAbsent(slotIndex) { AtomicInteger(0) }
        val totalWedged: Int
        synchronized(lock) {
            val current = slotWorkers[slotIndex]
            if (current === wedged) {
                totalWedged = counter.incrementAndGet()
                if (!closed.get() && totalWedged < maxWedgedWorkersPerSlot) {
                    slotWorkers[slotIndex] = createSlotWorker(slotIndex)
                } else {
                    slotWorkers.remove(slotIndex)
                }
            } else {
                totalWedged = counter.get()
            }
        }
        wedged.executor.shutdownNow()
        return totalWedged
    }

    private fun createSlotWorker(slotIndex: Int): SlotWorker {
        val gen = workerSeq.incrementAndGet()
        val exec =
                Executors.newSingleThreadExecutor { runnable ->
                    Thread(runnable, "TelephonySlot-${slotIndex}-w${gen}").apply {
                        isDaemon = true
                    }
                }
        return SlotWorker(gen, exec)
    }

    private fun daemonFactory(prefix: String, seq: AtomicInteger): ThreadFactory =
            ThreadFactory { runnable ->
                Thread(runnable, "${prefix}-${seq.incrementAndGet()}").apply { isDaemon = true }
            }
}
