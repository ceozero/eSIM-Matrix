package io.github.hg552.esimmatrix

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TelephonySlotExecutorTest {
    @Test
    fun wedgedSlotDoesNotBlockMetadataOrOtherSlotAndSelfRecovers() {
        val exec = TelephonySlotExecutor(maxWedgedWorkersPerSlot = 3)
        val releaseHungBinder = CountDownLatch(1)
        try {
            // 1. Simulate a Binder call on slot 1 that never responds (uninterruptible spin/wait)
            val hungStarted = CountDownLatch(1)
            val hungError = AtomicReference<Throwable>()
            val hungDone = CountDownLatch(1)

            exec.runOnSlot(
                    slotIndex = 1,
                    timeoutMs = 150,
                    action = {
                        hungStarted.countDown()
                        // Simulate non-interruptible Binder ioctl hang
                        while (releaseHungBinder.count > 0) {
                            try {
                                releaseHungBinder.await(50, TimeUnit.MILLISECONDS)
                            } catch (_: InterruptedException) {
                                // Native BinderProxy.transactNative ignores Thread.interrupt()
                            }
                        }
                        "never"
                    },
                    onSuccess = { hungDone.countDown() },
                    onError = { err ->
                        hungError.set(err)
                        hungDone.countDown()
                    },
            )
            assertTrue(hungStarted.await(1, TimeUnit.SECONDS))

            // 2. While slot 1 is wedged, metadata query (listSlots) must finish immediately
            val metaDone = CountDownLatch(1)
            val metaResult = AtomicReference<String>()
            exec.runMetadata(
                    timeoutMs = 1000,
                    action = { "slots-ok" },
                    onSuccess = {
                        metaResult.set(it)
                        metaDone.countDown()
                    },
                    onError = { metaDone.countDown() },
            )
            assertTrue(metaDone.await(1, TimeUnit.SECONDS))
            assertEquals("slots-ok", metaResult.get())

            // 3. While slot 1 is wedged, slot 0 (SIM1) must operate without blocking
            val slot0Done = CountDownLatch(1)
            val slot0Result = AtomicReference<String>()
            exec.runOnSlot(
                    slotIndex = 0,
                    timeoutMs = 1000,
                    action = { "sim1-ok" },
                    onSuccess = {
                        slot0Result.set(it)
                        slot0Done.countDown()
                    },
                    onError = { slot0Done.countDown() },
            )
            assertTrue(slot0Done.await(1, TimeUnit.SECONDS))
            assertEquals("sim1-ok", slot0Result.get())

            // 4. Slot 1's hung call must time out promptly and retire the wedged worker
            assertTrue(hungDone.await(2, TimeUnit.SECONDS))
            assertTrue(hungError.get() is TelephonySlotTimeoutException)
            assertEquals(1, exec.wedgedWorkerCount(1))

            // 5. Subsequent call on slot 1 runs on a fresh worker and succeeds immediately
            val recoveredDone = CountDownLatch(1)
            val recoveredResult = AtomicReference<String>()
            exec.runOnSlot(
                    slotIndex = 1,
                    timeoutMs = 1000,
                    action = { "sim2-recovered" },
                    onSuccess = {
                        recoveredResult.set(it)
                        recoveredDone.countDown()
                    },
                    onError = { recoveredDone.countDown() },
            )
            assertTrue(recoveredDone.await(1, TimeUnit.SECONDS))
            assertEquals("sim2-recovered", recoveredResult.get())
        } finally {
            releaseHungBinder.countDown()
            exec.shutdown()
        }
    }

    @Test
    fun repeatedWedgedWorkersTripSafetyCap() {
        val exec = TelephonySlotExecutor(maxWedgedWorkersPerSlot = 2)
        val releaseAll = CountDownLatch(1)
        try {
            repeat(2) {
                val done = CountDownLatch(1)
                val err = AtomicReference<Throwable>()
                exec.runOnSlot(
                        slotIndex = 0,
                        timeoutMs = 80,
                        action = {
                            while (releaseAll.count > 0) {
                                try {
                                    releaseAll.await(50, TimeUnit.MILLISECONDS)
                                } catch (_: InterruptedException) {
                                }
                            }
                            "never"
                        },
                        onSuccess = { done.countDown() },
                        onError = {
                            err.set(it)
                            done.countDown()
                        },
                )
                assertTrue(done.await(2, TimeUnit.SECONDS))
                assertTrue(err.get() is TelephonySlotTimeoutException)
            }

            // 3rd call must fail immediately without waiting or leaking more threads
            val fastDone = CountDownLatch(1)
            val fastErr = AtomicReference<Throwable>()
            val startNs = System.nanoTime()
            exec.runOnSlot(
                    slotIndex = 0,
                    timeoutMs = 5000,
                    action = { "should-not-run" },
                    onSuccess = { fastDone.countDown() },
                    onError = {
                        fastErr.set(it)
                        fastDone.countDown()
                    },
            )
            assertTrue(fastDone.await(1, TimeUnit.SECONDS))
            val elapsedMs = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - startNs)
            assertNotNull(fastErr.get())
            assertTrue(fastErr.get() is TelephonySlotTimeoutException)
            assertTrue("expected immediate fail-fast, took ${elapsedMs}ms", elapsedMs < 500)
        } finally {
            releaseAll.countDown()
            exec.shutdown()
        }
    }
}
