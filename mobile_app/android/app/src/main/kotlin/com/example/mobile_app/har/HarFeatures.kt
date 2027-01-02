package com.example.mobile_app.har

import java.util.Arrays
import kotlin.math.PI
import kotlin.math.acos
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.ln1p
import kotlin.math.sin
import kotlin.math.sqrt

data class GpsFix(
    val tMs: Double,
    val accuracyM: Double,
    val lat: Double,
    val lon: Double,
)

/**
 * Exact Kotlin port of train_har_v3.py's causal preprocessing and 122-feature extractor:
 *  - 100 Hz -> 50 Hz causal pair-mean downsampling
 *  - 128-sample @ 50 Hz window -> 111 motion features (97 base + 14 vertical/rotation/tilt/jerk)
 *  - 11 causal GPS features (trailing 5/10/15 s windows up to t_end)
 */
object HarFeatures {
    private const val EPS = 1e-9
    const val N_MOTION = 111
    const val N_GPS = 11
    const val N_TOTAL = N_MOTION + N_GPS

    /**
     * Causal 100 Hz -> 50 Hz pair-mean downsampling:
     * out[c][i] = 0.5 * (buf6[c][2*i] + buf6[c][2*i + 1])
     */
    fun downsamplePairMean(buf6: Array<DoubleArray>): Array<DoubleArray> {
        val m = buf6[0].size / 2
        return Array(6) { c ->
            val src = buf6[c]
            DoubleArray(m) { i -> 0.5 * (src[2 * i] + src[2 * i + 1]) }
        }
    }

    fun fftRadix2(re: DoubleArray, im: DoubleArray) {
        val n = re.size
        var j = 0
        for (i in 1 until n) {
            var bit = n shr 1
            while ((j and bit) != 0) {
                j = j xor bit
                bit = bit shr 1
            }
            j = j xor bit
            if (i < j) {
                val tr = re[i]; re[i] = re[j]; re[j] = tr
                val ti = im[i]; im[i] = im[j]; im[j] = ti
            }
        }
        var len = 2
        while (len <= n) {
            val ang = -2.0 * PI / len.toDouble()
            val wlenR = cos(ang)
            val wlenI = sin(ang)
            val half = len shr 1
            var i = 0
            while (i < n) {
                var wr = 1.0
                var wi = 0.0
                for (k in 0 until half) {
                    val uR = re[i + k]
                    val uI = im[i + k]
                    val vR = re[i + k + half] * wr - im[i + k + half] * wi
                    val vI = re[i + k + half] * wi + im[i + k + half] * wr
                    re[i + k] = uR + vR
                    im[i + k] = uI + vI
                    re[i + k + half] = uR - vR
                    im[i + k + half] = uI - vI
                    val nextWr = wr * wlenR - wi * wlenI
                    wi = wr * wlenI + wi * wlenR
                    wr = nextWr
                }
                i += len
            }
            len = len shl 1
        }
    }

    /**
     * win6: 6 channels x W samples (ax, ay, az, gx, gy, gz) at 50 Hz.
     * Matches train_har_v3.motion_features (111 features, exact order & float32 rounding).
     */
    fun extractMotionFeatures(win6: Array<DoubleArray>, fs: Int = 50): FloatArray {
        val w = win6[0].size
        val halfSpec = w / 2 + 1

        // Build 8 channels with float32-rounded raw inputs (matching W.astype(np.float32))
        val s = Array(8) { DoubleArray(w) }
        for (t in 0 until w) {
            val ax = win6[0][t].toFloat().toDouble()
            val ay = win6[1][t].toFloat().toDouble()
            val az = win6[2][t].toFloat().toDouble()
            val gx = win6[3][t].toFloat().toDouble()
            val gy = win6[4][t].toFloat().toDouble()
            val gz = win6[5][t].toFloat().toDouble()
            s[0][t] = ax
            s[1][t] = ay
            s[2][t] = az
            s[3][t] = gx
            s[4][t] = gy
            s[5][t] = gz
            s[6][t] = sqrt(ax * ax + ay * ay + az * az)
            s[7][t] = sqrt(gx * gx + gy * gy + gz * gz)
        }

        val hann = DoubleArray(w) { i -> 0.5 - 0.5 * cos(2.0 * PI * i.toDouble() / (w - 1).toDouble()) }
        val freqs = DoubleArray(halfSpec) { k -> k.toDouble() * fs.toDouble() / w.toDouble() }

        val mean = DoubleArray(8)
        val std = DoubleArray(8)
        val rms = DoubleArray(8)
        val mn = DoubleArray(8)
        val mx = DoubleArray(8)
        val zcr = DoubleArray(8)
        val dom = DoubleArray(8)
        val rLow = DoubleArray(8)
        val rGait = DoubleArray(8)
        val rMid = DoubleArray(8)
        val rHigh = DoubleArray(8)
        val entropy = DoubleArray(8)
        val acPeak = DoubleArray(8)
        val logE = DoubleArray(8)
        val centered = Array(8) { DoubleArray(w) }

        val re = DoubleArray(w)
        val im = DoubleArray(w)
        val spec = DoubleArray(halfSpec)
        val re2 = DoubleArray(2 * w)
        val im2 = DoubleArray(2 * w)
        val powRe = DoubleArray(2 * w)
        val powIm = DoubleArray(2 * w)

        for (ch in 0 until 8) {
            val arr = s[ch]
            var sum = 0.0
            var sqSum = 0.0
            var minV = Double.POSITIVE_INFINITY
            var maxV = Double.NEGATIVE_INFINITY
            for (t in 0 until w) {
                val v = arr[t]
                sum += v
                sqSum += v * v
                if (v < minV) minV = v
                if (v > maxV) maxV = v
            }
            val m = sum / w.toDouble()
            mean[ch] = m
            rms[ch] = sqrt(sqSum / w.toDouble())
            mn[ch] = minV
            mx[ch] = maxV

            val c = centered[ch]
            var cSqSum = 0.0
            var zcCount = 0
            var prevNeg = false
            for (t in 0 until w) {
                val cv = arr[t] - m
                c[t] = cv
                cSqSum += cv * cv
                val neg = java.lang.Double.doubleToRawLongBits(cv) < 0L
                if (t > 0 && neg != prevNeg) zcCount++
                prevNeg = neg
            }
            std[ch] = sqrt(cSqSum / w.toDouble())
            zcr[ch] = zcCount.toDouble() / (w - 1).toDouble()

            for (t in 0 until w) {
                re[t] = c[t] * hann[t]
                im[t] = 0.0
            }
            fftRadix2(re, im)

            var total = 0.0
            var bestK = 1
            var bestP = -1.0
            for (k in 0 until halfSpec) {
                val p = re[k] * re[k] + im[k] * im[k]
                spec[k] = p
                if (k >= 1) {
                    total += p
                    if (p > bestP) {
                        bestP = p
                        bestK = k
                    }
                }
            }
            total += EPS
            dom[ch] = freqs[bestK]

            var bLow = 0.0
            var bGait = 0.0
            var bMid = 0.0
            var bHigh = 0.0
            for (k in 0 until halfSpec) {
                val f = freqs[k]
                val p = spec[k]
                if (f >= 0.3 && f < 1.5) bLow += p
                if (f >= 1.5 && f < 3.0) bGait += p
                if (f >= 3.0 && f < 8.0) bMid += p
                if (f >= 8.0 && f < 25.0) bHigh += p
            }
            rLow[ch] = bLow / total
            rGait[ch] = bGait / total
            rMid[ch] = bMid / total
            rHigh[ch] = bHigh / total

            var ent = 0.0
            for (k in 1 until halfSpec) {
                val p = spec[k] / total
                ent -= p * ln(p + EPS)
            }
            entropy[ch] = ent
            logE[ch] = ln(total)

            // Autocorrelation via 2*W zero-padded FFT
            for (t in 0 until w) {
                re2[t] = c[t]
                re2[w + t] = 0.0
                im2[t] = 0.0
                im2[w + t] = 0.0
            }
            fftRadix2(re2, im2)
            for (k in 0 until 2 * w) {
                powRe[k] = re2[k] * re2[k] + im2[k] * im2[k]
                powIm[k] = 0.0
            }
            fftRadix2(powRe, powIm)
            val inv2W = 1.0 / (2 * w).toDouble()
            val ac0 = powRe[0] * inv2W + EPS
            var peak = Double.NEGATIVE_INFINITY
            for (lag in 15 until 50) {
                val v = (powRe[lag] * inv2W) / ac0
                if (v > peak) peak = v
            }
            acPeak[ch] = peak
        }

        val out = FloatArray(N_MOTION)
        var pos = 0
        val groups = arrayOf(std, rms, zcr, dom, rLow, rGait, rMid, rHigh, entropy, acPeak, logE)
        for (g in groups) {
            for (j in 0 until 8) {
                out[pos++] = g[j].toFloat()
            }
        }
        out[pos++] = mean[6].toFloat()
        out[pos++] = mean[7].toFloat()
        out[pos++] = mn[6].toFloat()
        out[pos++] = mn[7].toFloat()
        out[pos++] = mx[6].toFloat()
        out[pos++] = mx[7].toFloat()

        val pairs = arrayOf(intArrayOf(0, 1), intArrayOf(0, 2), intArrayOf(1, 2))
        for (pair in pairs) {
            val i = pair[0]
            val j = pair[1]
            var cov = 0.0
            for (t in 0 until w) {
                cov += centered[i][t] * centered[j][t]
            }
            cov /= w.toDouble()
            out[pos++] = (cov / (std[i] * std[j] + EPS)).toFloat()
        }

        // ---- 14 new v3 motion features (vertical / horizontal / rotation / tilt / jerk) ----
        val gxEst = mean[0]
        val gyEst = mean[1]
        val gzEst = mean[2]
        val gNorm = sqrt(gxEst * gxEst + gyEst * gyEst + gzEst * gzEst) + EPS
        val gdX = gxEst / gNorm
        val gdY = gyEst / gNorm
        val gdZ = gzEst / gNorm

        val vert = DoubleArray(w)
        var vSum = 0.0
        var hSqSum = 0.0
        var gyroSqSum = 0.0
        for (t in 0 until w) {
            val dx = s[0][t] - gxEst
            val dy = s[1][t] - gyEst
            val dz = s[2][t] - gzEst
            val vt = dx * gdX + dy * gdY + dz * gdZ
            vert[t] = vt
            vSum += vt
            val hx = dx - vt * gdX
            val hy = dy - vt * gdY
            val hz = dz - vt * gdZ
            hSqSum += hx * hx + hy * hy + hz * hz
            val gxt = s[3][t]
            val gyt = s[4][t]
            val gzt = s[5][t]
            gyroSqSum += gxt * gxt + gyt * gyt + gzt * gzt
        }
        val vMean = vSum / w.toDouble()
        val vc = DoubleArray(w)
        var vSqSum = 0.0
        for (t in 0 until w) {
            val cv = vert[t] - vMean
            vc[t] = cv
            vSqSum += cv * cv
        }
        val vStd = sqrt(vSqSum / w.toDouble())
        val hRms = sqrt(hSqSum / w.toDouble())
        val vHRatio = vStd / (hRms + 0.02)

        for (t in 0 until w) {
            re[t] = vc[t] * hann[t]
            im[t] = 0.0
        }
        fftRadix2(re, im)
        val vSpec = DoubleArray(halfSpec)
        val vBody = DoubleArray(halfSpec - 1)
        var vTot = 0.0
        var vBestK = 1
        var vBestP = -1.0
        for (k in 0 until halfSpec) {
            val p = re[k] * re[k] + im[k] * im[k]
            vSpec[k] = p
            if (k >= 1) {
                vBody[k - 1] = p
                vTot += p
                if (p > vBestP) {
                    vBestP = p
                    vBestK = k
                }
            }
        }
        vTot += EPS
        val vDom = freqs[vBestK]

        var vbLow = 0.0
        var vbGait = 0.0
        var vbHigh = 0.0
        var vGaitMax = Double.NEGATIVE_INFINITY
        for (k in 0 until halfSpec) {
            val f = freqs[k]
            val p = vSpec[k]
            if (f >= 0.3 && f < 1.2) vbLow += p
            if (f >= 1.2 && f < 3.2) {
                vbGait += p
                if (p > vGaitMax) vGaitMax = p
            }
            if (f >= 6.0 && f < 25.0) vbHigh += p
        }
        val vRLow = vbLow / vTot
        val vRGait = vbGait / vTot
        val vRHigh = vbHigh / vTot
        val vMed = median(vBody)
        val vPeakiness = ln1p(vGaitMax / (vMed + EPS))

        // Vertical autocorrelation
        for (t in 0 until w) {
            re2[t] = vc[t]
            re2[w + t] = 0.0
            im2[t] = 0.0
            im2[w + t] = 0.0
        }
        fftRadix2(re2, im2)
        for (k in 0 until 2 * w) {
            powRe[k] = re2[k] * re2[k] + im2[k] * im2[k]
            powIm[k] = 0.0
        }
        fftRadix2(powRe, powIm)
        val inv2W = 1.0 / (2 * w).toDouble()
        val vac0 = powRe[0] * inv2W + EPS
        var vAcPeak = Double.NEGATIVE_INFINITY
        var vAcLagIdx = 15
        for (lag in 15 until 50) {
            val v = (powRe[lag] * inv2W) / vac0
            if (v > vAcPeak) {
                vAcPeak = v
                vAcLagIdx = lag
            }
        }
        val vAcLag = vAcLagIdx.toDouble() / fs.toDouble()

        val gyroRms = sqrt(gyroSqSum / w.toDouble())
        val rotTrans = gyroRms / (vStd + hRms + 0.05)

        val halfW = w / 2
        var a1x = 0.0; var a1y = 0.0; var a1z = 0.0
        var a2x = 0.0; var a2y = 0.0; var a2z = 0.0
        for (t in 0 until halfW) {
            a1x += s[0][t]; a1y += s[1][t]; a1z += s[2][t]
            a2x += s[0][halfW + t]; a2y += s[1][halfW + t]; a2z += s[2][halfW + t]
        }
        a1x /= halfW; a1y /= halfW; a1z /= halfW
        a2x /= halfW; a2y /= halfW; a2z /= halfW
        val a1Norm = sqrt(a1x * a1x + a1y * a1y + a1z * a1z)
        val a2Norm = sqrt(a2x * a2x + a2y * a2y + a2z * a2z)
        val cosAng = ((a1x * a2x + a1y * a2y + a1z * a2z) / (a1Norm * a2Norm + EPS)).coerceIn(-1.0, 1.0)
        val tiltDelta = acos(cosAng)

        var jerkSq = 0.0
        for (t in 0 until w - 1) {
            val dv = vert[t + 1] - vert[t]
            jerkSq += dv * dv
        }
        val jerkRms = sqrt(jerkSq / (w - 1).toDouble()) * fs.toDouble()

        // Order matches train_har_v3.NEW_MOTION_NAMES exactly
        out[pos++] = vStd.toFloat()
        out[pos++] = hRms.toFloat()
        out[pos++] = vHRatio.toFloat()
        out[pos++] = vDom.toFloat()
        out[pos++] = vRLow.toFloat()
        out[pos++] = vRGait.toFloat()
        out[pos++] = vRHigh.toFloat()
        out[pos++] = vPeakiness.toFloat()
        out[pos++] = vAcPeak.toFloat()
        out[pos++] = vAcLag.toFloat()
        out[pos++] = gyroRms.toFloat()
        out[pos++] = rotTrans.toFloat()
        out[pos++] = tiltDelta.toFloat()
        out[pos++] = jerkRms.toFloat()

        return out
    }

    fun haversine(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
        val r = 6371000.0
        val p1 = Math.toRadians(lat1)
        val p2 = Math.toRadians(lat2)
        val dphi = p2 - p1
        val dl = Math.toRadians(lon2 - lon1)
        val s1 = sin(dphi * 0.5)
        val s2 = sin(dl * 0.5)
        val a = (s1 * s1 + cos(p1) * cos(p2) * s2 * s2).coerceIn(0.0, 1.0)
        return 2.0 * r * asin(sqrt(a))
    }

    /**
     * Causal 11 GPS features matching train_har_v3.gps_features in exact GPS_NAMES order:
     *   0: gps_speed_med10
     *   1: gps_speed_max15
     *   2: gps_speed_std15
     *   3: gps_disp5
     *   4: gps_disp10
     *   5: gps_disp15
     *   6: gps_path15
     *   7: gps_disp_ratio10
     *   8: gps_acc_med
     *   9: gps_nfix15
     *  10: gps_has
     */
    fun extractGpsFeatures(rawFixes: List<GpsFix>, tEndMs: Double): FloatArray {
        val out = FloatArray(N_GPS) { -1.0f }
        out[9] = 0.0f // gps_nfix15
        out[10] = 0.0f // gps_has

        val fixes = rawFixes.filter { it.accuracyM > 0.0 && it.accuracyM < 50.0 }
            .sortedBy { it.tMs }
        if (fixes.size < 2) return out

        val n = fixes.size
        val ts = DoubleArray(n) { fixes[it].tMs }

        // hi = number of fixes with tMs <= tEndMs (searchsorted side='right')
        val hi = upperBound(ts, tEndMs)
        val lo5 = upperBound(ts, tEndMs - 5_000.0)
        val lo10 = upperBound(ts, tEndMs - 10_000.0)
        val lo15 = upperBound(ts, tEndMs - 15_000.0)

        fun disp(lo: Int): Float {
            if (hi - lo < 2) return -1.0f
            val f0 = fixes[lo]
            val f1 = fixes[hi - 1]
            return haversine(f0.lat, f0.lon, f1.lat, f1.lon).toFloat()
        }

        out[3] = disp(lo5)
        out[4] = disp(lo10)
        out[5] = disp(lo15)

        val cnt15 = hi - lo15
        out[9] = cnt15.toFloat()
        if (cnt15 < 2) return out
        out[10] = 1.0f

        // Path length and consecutive speeds in [lo15, hi)
        var path15 = 0.0
        val sv15 = ArrayList<Double>(cnt15)
        val sv10 = ArrayList<Double>(maxOf(0, hi - lo10))
        for (j in lo15 until hi - 1) {
            val dt = (fixes[j + 1].tMs - fixes[j].tMs) / 1000.0
            if (dt > 0.2) {
                val d = haversine(fixes[j].lat, fixes[j].lon, fixes[j + 1].lat, fixes[j + 1].lon)
                path15 += d
                val v = d / dt
                sv15.add(v)
                if (j >= lo10) sv10.add(v)
            }
        }
        out[6] = path15.toFloat()

        val acc15 = DoubleArray(cnt15) { fixes[lo15 + it].accuracyM }
        val accMed = median(acc15)
        out[8] = accMed.toFloat()

        if (sv15.isNotEmpty()) {
            var mx = Double.NEGATIVE_INFINITY
            var sum = 0.0
            for (v in sv15) {
                if (v > mx) mx = v
                sum += v
            }
            val mean = sum / sv15.size.toDouble()
            var sq = 0.0
            for (v in sv15) {
                val d = v - mean
                sq += d * d
            }
            out[1] = mx.toFloat()
            out[2] = sqrt(sq / sv15.size.toDouble()).toFloat()
        }

        if (sv10.isNotEmpty()) {
            val arr10 = DoubleArray(sv10.size) { sv10[it] }
            out[0] = median(arr10).toFloat()
        }

        val d10 = out[4]
        val am = out[8]
        if (d10 >= 0.0f && am >= 0.0f) {
            out[7] = (d10.toDouble() / (am.toDouble() + 1.0)).toFloat()
        }
        return out
    }

    fun extractAllFeatures122(
        raw256Ch6: Array<DoubleArray>,
        fixes: List<GpsFix>,
        tEndMs: Double,
        fs: Int = 50,
    ): FloatArray {
        val win50 = downsamplePairMean(raw256Ch6)
        val mf = extractMotionFeatures(win50, fs)
        val gf = extractGpsFeatures(fixes, tEndMs)
        val out = FloatArray(N_TOTAL)
        System.arraycopy(mf, 0, out, 0, N_MOTION)
        System.arraycopy(gf, 0, out, N_MOTION, N_GPS)
        return out
    }

    private fun upperBound(arr: DoubleArray, target: Double): Int {
        var lo = 0
        var hi = arr.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (arr[mid] <= target) lo = mid + 1 else hi = mid
        }
        return lo
    }

    private fun median(arr: DoubleArray): Double {
        val copy = arr.copyOf()
        Arrays.sort(copy)
        val n = copy.size
        val mid = n ushr 1
        return if ((n and 1) == 1) copy[mid] else 0.5 * (copy[mid - 1] + copy[mid])
    }
}
