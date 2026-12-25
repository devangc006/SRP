package com.beatrecorder.app

import java.util.ArrayDeque
import java.util.concurrent.ConcurrentLinkedQueue
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

data class HarPrediction(
    val windowIndex: Int,
    val tMidMs: Long,
    val rawClassIndex: Int,
    val rawActivity: String,
    val smoothedClassIndex: Int,
    val smoothedActivity: String,
    val confidence: Double,
    val probaStill: Double,
    val probaWalk: Double,
    val probaVehicle: Double,
    val inferenceMs: Double,
    val smoothedHistorySize: Int,
    val gpsAvailable: Boolean,
) {
    fun toMap(): Map<String, Any> = mapOf(
        "windowIndex" to windowIndex,
        "tMidMs" to tMidMs,
        "rawActivity" to rawActivity,
        "smoothedActivity" to smoothedActivity,
        "confidence" to confidence,
        "probaStill" to probaStill,
        "probaWalk" to probaWalk,
        "probaVehicle" to probaVehicle,
        "inferenceMs" to inferenceMs,
        "smoothedHistorySize" to smoothedHistorySize,
        "gpsAvailable" to gpsAvailable,
    )
}

/**
 * Live v3 HAR pipeline (100% causal):
 *  - Linearly resamples raw accel + gyro onto an exact 10 ms (100 Hz) grid (gap > 200 ms flagged)
 *  - Every 128 new 100 Hz samples (1.28 s) after the first 256 samples (2.56 s):
 *      - Skips windows containing a sensor gap and resets smoothing
 *      - Causal pair-mean downsampling (256 @ 100 Hz -> 128 @ 50 Hz)
 *      - Extracts 111 motion features + 11 causal trailing GPS features = 122 features
 *      - Runs v3 Random Forest (200 trees)
 *      - Applies causal majority-vote smoothing over last K contiguous windows (default K=10)
 */
class HarLivePredictor(
    private val model: HarModel,
    private val smoothK: Int = model.smoothK,
    private val onPrediction: ((HarPrediction) -> Unit)? = null,
) {
    companion object {
        const val STEP_MS = 10L
        const val GAP_THRESHOLD_MS = 200.0
        const val WINDOW_SAMPLES_100HZ = 256 // 128 @ 50 Hz = 2.56 s
        const val HOP_SAMPLES_100HZ = 128    // 64 @ 50 Hz = 1.28 s
        const val GPS_RETAIN_MS = 25_000.0
        const val MAX_HISTORY = 12
    }

    private data class RawSample3(val tMs: Double, val x: Double, val y: Double, val z: Double)

    private val incomingAccel = ConcurrentLinkedQueue<RawSample3>()
    private val incomingGyro = ConcurrentLinkedQueue<RawSample3>()
    private val incomingGps = ConcurrentLinkedQueue<GpsFix>()

    // Owned exclusively by worker thread
    private val rawAccel = ArrayList<RawSample3>(512)
    private val rawGyro = ArrayList<RawSample3>(512)
    private val gpsHistory = ArrayList<GpsFix>(64)
    private var nextGridMs: Long = Long.MIN_VALUE

    // Ring buffer of exactly 256 samples @ 100 Hz (2.56 s — all that causal pairmean needs)
    private val gridT = LongArray(WINDOW_SAMPLES_100HZ)
    private val gridCh = Array(6) { DoubleArray(WINDOW_SAMPLES_100HZ) }
    private val gridGap = BooleanArray(WINDOW_SAMPLES_100HZ)
    private var gridCount = 0
    private var gridHead = 0
    private var totalGridSamples: Long = 0L
    private var nextInferAtTotal: Long = WINDOW_SAMPLES_100HZ.toLong()

    // Causal majority-vote smoothing over contiguous windows
    private val smoothWindow = ArrayDeque<Int>(smoothK + 1)
    private var windowCounter = 0

    @Volatile
    var latestPrediction: HarPrediction? = null
        private set

    @Volatile
    var bufferedSamples100Hz: Int = 0
        private set

    @Volatile
    var lastSkipReason: String? = null
        private set

    private val recentLock = Any()
    private val recentPredictions = ArrayDeque<HarPrediction>(MAX_HISTORY + 1)

    fun onAccel(tMs: Double, x: Float, y: Float, z: Float) {
        if (!tMs.isFinite()) return
        incomingAccel.add(
            RawSample3(tMs, finite(x.toDouble()), finite(y.toDouble()), finite(z.toDouble()))
        )
    }

    fun onGyro(tMs: Double, x: Float, y: Float, z: Float) {
        if (!tMs.isFinite()) return
        incomingGyro.add(
            RawSample3(tMs, finite(x.toDouble()), finite(y.toDouble()), finite(z.toDouble()))
        )
    }

    fun onGps(tMs: Double, accuracyM: Double, lat: Double, lon: Double) {
        if (!tMs.isFinite() || !accuracyM.isFinite() || !lat.isFinite() || !lon.isFinite()) return
        if (accuracyM <= 0.0 || accuracyM >= 50.0) return
        incomingGps.add(GpsFix(tMs, accuracyM, lat, lon))
    }

    fun getRecentPredictions(): List<HarPrediction> {
        synchronized(recentLock) {
            return recentPredictions.toList()
        }
    }

    fun reset() {
        incomingAccel.clear()
        incomingGyro.clear()
        incomingGps.clear()
        rawAccel.clear()
        rawGyro.clear()
        gpsHistory.clear()
        nextGridMs = Long.MIN_VALUE
        gridCount = 0
        gridHead = 0
        totalGridSamples = 0L
        nextInferAtTotal = WINDOW_SAMPLES_100HZ.toLong()
        smoothWindow.clear()
        windowCounter = 0
        latestPrediction = null
        bufferedSamples100Hz = 0
        lastSkipReason = null
        synchronized(recentLock) { recentPredictions.clear() }
    }

    fun processPending(): List<HarPrediction> {
        drainQueue(incomingAccel, rawAccel)
        drainQueue(incomingGyro, rawGyro)
        while (true) {
            val fix = incomingGps.poll() ?: break
            gpsHistory.add(fix)
        }

        if (rawAccel.size < 2 || rawGyro.size < 2) {
            return emptyList()
        }

        val firstCommon = max(rawAccel.first().tMs, rawGyro.first().tMs)
        val lastCommon = min(rawAccel.last().tMs, rawGyro.last().tMs)
        val gridEndMs = (floor(lastCommon / STEP_MS.toDouble()).toLong()) * STEP_MS

        if (nextGridMs == Long.MIN_VALUE) {
            nextGridMs = (ceil(firstCommon / STEP_MS.toDouble()).toLong()) * STEP_MS
        }
        if (gridEndMs < nextGridMs) {
            return emptyList()
        }

        var accIdx = 0
        var gyroIdx = 0
        val produced = ArrayList<HarPrediction>()

        var tInt = nextGridMs
        while (tInt <= gridEndMs) {
            val t = tInt.toDouble()
            accIdx = advanceIndex(rawAccel, accIdx, t)
            gyroIdx = advanceIndex(rawGyro, gyroIdx, t)

            val accGap = (rawAccel[accIdx + 1].tMs - rawAccel[accIdx].tMs) > GAP_THRESHOLD_MS &&
                (t - rawAccel[accIdx].tMs) > 1e-6 &&
                (rawAccel[accIdx + 1].tMs - t) > 1e-6
            val gyroGap = (rawGyro[gyroIdx + 1].tMs - rawGyro[gyroIdx].tMs) > GAP_THRESHOLD_MS &&
                (t - rawGyro[gyroIdx].tMs) > 1e-6 &&
                (rawGyro[gyroIdx + 1].tMs - t) > 1e-6
            val isGap = accGap || gyroGap

            val a0 = rawAccel[accIdx]
            val a1 = rawAccel[accIdx + 1]
            val aDt = a1.tMs - a0.tMs
            val aAlpha = if (aDt > 1e-9) ((t - a0.tMs) / aDt).coerceIn(0.0, 1.0) else 0.0

            val g0 = rawGyro[gyroIdx]
            val g1 = rawGyro[gyroIdx + 1]
            val gDt = g1.tMs - g0.tMs
            val gAlpha = if (gDt > 1e-9) ((t - g0.tMs) / gDt).coerceIn(0.0, 1.0) else 0.0

            pushGridSample(
                tInt,
                a0.x + aAlpha * (a1.x - a0.x),
                a0.y + aAlpha * (a1.y - a0.y),
                a0.z + aAlpha * (a1.z - a0.z),
                g0.x + gAlpha * (g1.x - g0.x),
                g0.y + gAlpha * (g1.y - g0.y),
                g0.z + gAlpha * (g1.z - g0.z),
                isGap,
            )

            tInt += STEP_MS

            if (totalGridSamples >= nextInferAtTotal) {
                nextInferAtTotal = totalGridSamples + HOP_SAMPLES_100HZ
                runInferenceOnLatestWindow()?.let { pred ->
                    produced.add(pred)
                    onPrediction?.invoke(pred)
                }
            }
        }
        nextGridMs = tInt
        bufferedSamples100Hz = gridCount

        if (accIdx > 0) rawAccel.subList(0, accIdx).clear()
        if (gyroIdx > 0) rawGyro.subList(0, gyroIdx).clear()

        // Prune GPS fixes older than 25 s behind the latest grid timestamp
        val cutoff = gridEndMs.toDouble() - GPS_RETAIN_MS
        if (gpsHistory.size > 32) {
            gpsHistory.removeAll { it.tMs < cutoff }
        }

        return produced
    }

    private fun runInferenceOnLatestWindow(): HarPrediction? {
        if (gridCount < WINDOW_SAMPLES_100HZ) return null

        for (i in 0 until WINDOW_SAMPLES_100HZ) {
            val slot = (gridHead + i) % WINDOW_SAMPLES_100HZ
            if (gridGap[slot]) {
                smoothWindow.clear()
                lastSkipReason = "sensor_gap"
                return null
            }
        }

        val tStartNs = System.nanoTime()

        val raw256 = Array(6) { DoubleArray(WINDOW_SAMPLES_100HZ) }
        for (i in 0 until WINDOW_SAMPLES_100HZ) {
            val slot = (gridHead + i) % WINDOW_SAMPLES_100HZ
            for (c in 0 until 6) {
                raw256[c][i] = gridCh[c][slot]
            }
        }

        // Pair-mean timestamps: t_start = gridT[1], t_end = gridT[255]
        val slotStart = (gridHead + 1) % WINDOW_SAMPLES_100HZ
        val slotEnd = (gridHead + WINDOW_SAMPLES_100HZ - 1) % WINDOW_SAMPLES_100HZ
        val tEndMs = gridT[slotEnd].toDouble()
        val tMidMs = (gridT[slotStart] + gridT[slotEnd]) / 2L

        val features = HarFeatures.extractAllFeatures122(raw256, gpsHistory, tEndMs, model.fs)
        val gpsAvailable = features[HarFeatures.N_TOTAL - 1] > 0.5f
        val proba = model.predictProba(features)

        var rawCls = 0
        var bestP = proba[0]
        for (c in 1 until proba.size) {
            if (proba[c] > bestP) {
                bestP = proba[c]
                rawCls = c
            }
        }

        smoothWindow.addLast(rawCls)
        while (smoothWindow.size > smoothK) {
            smoothWindow.removeFirst()
        }
        val votes = IntArray(model.nClasses)
        for (cls in smoothWindow) votes[cls]++
        var smoothedCls = 0
        var bestVotes = votes[0]
        for (c in 1 until votes.size) {
            if (votes[c] > bestVotes) {
                bestVotes = votes[c]
                smoothedCls = c
            }
        }

        val inferenceMs = (System.nanoTime() - tStartNs) / 1e6

        val pred = HarPrediction(
            windowIndex = windowCounter++,
            tMidMs = tMidMs,
            rawClassIndex = rawCls,
            rawActivity = model.classes[rawCls],
            smoothedClassIndex = smoothedCls,
            smoothedActivity = model.classes[smoothedCls],
            confidence = bestP,
            probaStill = if (proba.isNotEmpty()) proba[0] else 0.0,
            probaWalk = if (proba.size > 1) proba[1] else 0.0,
            probaVehicle = if (proba.size > 2) proba[2] else 0.0,
            inferenceMs = inferenceMs,
            smoothedHistorySize = smoothWindow.size,
            gpsAvailable = gpsAvailable,
        )

        lastSkipReason = null
        latestPrediction = pred
        synchronized(recentLock) {
            recentPredictions.addLast(pred)
            while (recentPredictions.size > MAX_HISTORY) {
                recentPredictions.removeFirst()
            }
        }
        return pred
    }

    private fun pushGridSample(
        tMs: Long,
        ax: Double, ay: Double, az: Double,
        gx: Double, gy: Double, gz: Double,
        isGap: Boolean,
    ) {
        val slot = if (gridCount < WINDOW_SAMPLES_100HZ) {
            val s = (gridHead + gridCount) % WINDOW_SAMPLES_100HZ
            gridCount++
            s
        } else {
            val s = gridHead
            gridHead = (gridHead + 1) % WINDOW_SAMPLES_100HZ
            s
        }
        gridT[slot] = tMs
        gridCh[0][slot] = ax
        gridCh[1][slot] = ay
        gridCh[2][slot] = az
        gridCh[3][slot] = gx
        gridCh[4][slot] = gy
        gridCh[5][slot] = gz
        gridGap[slot] = isGap
        totalGridSamples++
    }

    private fun drainQueue(queue: ConcurrentLinkedQueue<RawSample3>, dst: ArrayList<RawSample3>) {
        while (true) {
            val item = queue.poll() ?: break
            if (dst.isNotEmpty() && item.tMs < dst.last().tMs) continue
            dst.add(item)
        }
    }

    private fun advanceIndex(samples: ArrayList<RawSample3>, startIdx: Int, t: Double): Int {
        var idx = startIdx
        val lastBracket = samples.size - 2
        while (idx < lastBracket && samples[idx + 1].tMs <= t) {
            idx++
        }
        return idx
    }

    private fun finite(v: Double): Double = if (v.isNaN() || v.isInfinite()) 0.0 else v
}
