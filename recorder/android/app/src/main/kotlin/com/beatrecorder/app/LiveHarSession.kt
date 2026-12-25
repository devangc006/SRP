package com.beatrecorder.app

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.core.app.ActivityCompat
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.location.FusedLocationProviderClient
import com.google.android.gms.location.LocationCallback
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationResult
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.max

/**
 * Standalone live HAR v3 prediction session (accel + gyro at 100 Hz, plus optional 1 Hz GPS
 * when location permission is already granted; zero disk writes).
 */
class LiveHarSession(
    private val context: Context,
    private val onUpdate: (Map<String, Any?>) -> Unit,
) : SensorEventListener {

    private val sensorManager = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val running = AtomicBoolean(false)

    private var fusedLocationClient: FusedLocationProviderClient? = null
    private var fusedLocationCallback: LocationCallback? = null
    private var locationManager: LocationManager? = null
    private var gpsLocationListener: LocationListener? = null

    private var executor: ScheduledExecutorService? = null
    @Volatile private var predictor: HarLivePredictor? = null
    @Volatile private var harStatus: String = "idle"
    private val predictionCount = AtomicInteger(0)

    private var startWallMs: Long = 0L
    private var startElapsedNs: Long = 0L
    private val accelCount1s = AtomicInteger(0)
    private val gyroCount1s = AtomicInteger(0)
    @Volatile private var lastAccelHz = 0
    @Volatile private var lastGyroHz = 0

    private val tickRunnable = object : Runnable {
        override fun run() {
            if (!running.get()) return
            lastAccelHz = accelCount1s.getAndSet(0)
            lastGyroHz = gyroCount1s.getAndSet(0)
            emitSnapshot()
            mainHandler.postDelayed(this, 1000L)
        }
    }

    fun start(): Boolean {
        if (!running.compareAndSet(false, true)) return true

        val accel = sensorManager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
        val gyro = sensorManager.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
        if (accel == null || gyro == null) {
            harStatus = "error:missing_sensors"
            running.set(false)
            emitSnapshot()
            return false
        }

        startWallMs = System.currentTimeMillis()
        startElapsedNs = SystemClock.elapsedRealtimeNanos()
        accelCount1s.set(0)
        gyroCount1s.set(0)
        lastAccelHz = 0
        lastGyroHz = 0
        predictionCount.set(0)
        harStatus = "loading"
        emitSnapshot()

        sensorManager.registerListener(this, accel, 10_000, 0)
        sensorManager.registerListener(this, gyro, 10_000, 0)
        startOptionalLocationUpdates()

        val exec = Executors.newSingleThreadScheduledExecutor { r ->
            Thread(r, "BeatRecorderLiveHar").apply { isDaemon = true }
        }
        executor = exec
        exec.execute {
            try {
                val model = HarModelCache.getOrLoad(context.applicationContext)
                if (!running.get()) return@execute
                predictor = HarLivePredictor(model) {
                    predictionCount.incrementAndGet()
                    harStatus = "active"
                    emitSnapshot()
                }
                harStatus = "buffering"
                emitSnapshot()
                exec.scheduleWithFixedDelay({
                    if (!running.get()) return@scheduleWithFixedDelay
                    try {
                        val p = predictor ?: return@scheduleWithFixedDelay
                        p.processPending()
                        if (p.lastSkipReason == "sensor_gap") {
                            harStatus = "gap"
                        }
                    } catch (e: Exception) {
                        harStatus = "error:${e.javaClass.simpleName}"
                        emitSnapshot()
                    }
                }, 250L, 250L, TimeUnit.MILLISECONDS)
            } catch (e: Exception) {
                harStatus = "error:${e.message ?: e.javaClass.simpleName}"
                emitSnapshot()
            }
        }

        mainHandler.postDelayed(tickRunnable, 1000L)
        return true
    }

    fun stop() {
        if (!running.getAndSet(false)) return
        mainHandler.removeCallbacks(tickRunnable)
        try {
            sensorManager.unregisterListener(this)
        } catch (_: Exception) {}
        stopOptionalLocationUpdates()
        executor?.shutdownNow()
        executor = null
        predictor = null
        harStatus = "stopped"
        emitSnapshot()
    }

    private fun startOptionalLocationUpdates() {
        val hasFine = ActivityCompat.checkSelfPermission(
            context, Manifest.permission.ACCESS_FINE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
        val hasCoarse = ActivityCompat.checkSelfPermission(
            context, Manifest.permission.ACCESS_COARSE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasFine && !hasCoarse) return

        val playAvailable = GoogleApiAvailability.getInstance()
            .isGooglePlayServicesAvailable(context) == ConnectionResult.SUCCESS
        if (playAvailable) {
            try {
                fusedLocationClient = LocationServices.getFusedLocationProviderClient(context)
                val req = LocationRequest.Builder(Priority.PRIORITY_HIGH_ACCURACY, 1000L)
                    .setMinUpdateIntervalMillis(500L)
                    .build()
                fusedLocationCallback = object : LocationCallback() {
                    override fun onLocationResult(result: LocationResult) {
                        for (loc in result.locations) feedLocation(loc)
                    }
                }
                fusedLocationClient?.requestLocationUpdates(
                    req, fusedLocationCallback!!, Looper.getMainLooper()
                )
                return
            } catch (_: Exception) {}
        }

        try {
            locationManager = context.getSystemService(Context.LOCATION_SERVICE) as LocationManager
            gpsLocationListener = object : LocationListener {
                override fun onLocationChanged(location: Location) = feedLocation(location)
                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
                override fun onProviderEnabled(provider: String) {}
                override fun onProviderDisabled(provider: String) {}
            }
            if (locationManager?.isProviderEnabled(LocationManager.GPS_PROVIDER) == true) {
                locationManager?.requestLocationUpdates(
                    LocationManager.GPS_PROVIDER, 1000L, 0f,
                    gpsLocationListener!!, Looper.getMainLooper()
                )
            }
        } catch (_: Exception) {}
    }

    private fun stopOptionalLocationUpdates() {
        try {
            fusedLocationCallback?.let { fusedLocationClient?.removeLocationUpdates(it) }
        } catch (_: Exception) {}
        try {
            gpsLocationListener?.let { locationManager?.removeUpdates(it) }
        } catch (_: Exception) {}
        fusedLocationCallback = null
        gpsLocationListener = null
    }

    private fun feedLocation(loc: Location) {
        if (!running.get()) return
        val tMs = startWallMs.toDouble() + (loc.elapsedRealtimeNanos - startElapsedNs).toDouble() / 1_000_000.0
        predictor?.onGps(tMs, loc.accuracy.toDouble(), loc.latitude, loc.longitude)
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (!running.get()) return
        val tMs = startWallMs.toDouble() + (event.timestamp - startElapsedNs).toDouble() / 1_000_000.0
        when (event.sensor.type) {
            Sensor.TYPE_ACCELEROMETER -> {
                accelCount1s.incrementAndGet()
                predictor?.onAccel(tMs, event.values[0], event.values[1], event.values[2])
            }
            Sensor.TYPE_GYROSCOPE -> {
                gyroCount1s.incrementAndGet()
                predictor?.onGyro(tMs, event.values[0], event.values[1], event.values[2])
            }
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    private fun emitSnapshot() {
        val p = predictor
        val elapsedMs = if (startWallMs > 0L) max(0L, System.currentTimeMillis() - startWallMs) else 0L
        val payload = mapOf(
            "running" to running.get(),
            "elapsedMs" to elapsedMs,
            "accelHz" to lastAccelHz,
            "gyroHz" to lastGyroHz,
            "har" to mapOf(
                "enabled" to true,
                "status" to harStatus,
                "bufferedSamples" to (p?.bufferedSamples100Hz ?: 0),
                "predictionCount" to predictionCount.get(),
                "latest" to p?.latestPrediction?.toMap(),
                "recent" to (p?.getRecentPredictions()?.map { it.toMap() } ?: emptyList<Map<String, Any>>()),
            ),
        )
        mainHandler.post { onUpdate(payload) }
    }
}
