package com.example.mobile_app.har

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.max

/**
 * Duty-aware foreground location & on-device HAR v3 service (no raw CSV disk writes).
 *
 * Modes:
 *  - OFF: stops service and releases sensors/wakelock.
 *  - PATROL_BURST: 15 s accel+gyro burst every 60 s (~75% less IMU overhead, exact K=10
 *    smoothing windows per burst), keeping trailing 15 s GPS warm. Automatically upgrades
 *    to continuous mode while plugged into a charger.
 *  - OPERATION_CONTINUOUS: continuous 100 Hz accel+gyro (1.28 s prediction hop) with
 *    PARTIAL_WAKE_LOCK so tracking survives screen lock during active operations.
 *
 * Battery guardrail: if battery <= 15% and not charging, IMU/HAR is paused automatically
 * (sensorHealth = "BATTERY_LOW_PAUSED") while keeping GPS alive.
 */
class DutyHarService : Service(), SensorEventListener {

    enum class Mode(val wire: String) {
        OFF("OFF"),
        PATROL_BURST("PATROL_BURST"),
        OPERATION_CONTINUOUS("OPERATION_CONTINUOUS");

        companion object {
            fun parse(raw: String?): Mode = when (raw?.uppercase()) {
                "OPERATION_CONTINUOUS", "ON_OPERATION" -> OPERATION_CONTINUOUS
                "PATROL_BURST", "PATROLLING" -> PATROL_BURST
                else -> OFF
            }
        }
    }

    companion object {
        const val ACTION_SET_MODE = "com.example.mobile_app.har.ACTION_SET_MODE"
        const val EXTRA_MODE = "mode"

        private const val CHANNEL_ID = "kcp_duty_har_channel"
        private const val NOTIFICATION_ID = 2041

        const val BURST_DURATION_MS = 15_000L
        const val BURST_INTERVAL_MS = 60_000L
        const val BATTERY_PAUSE_THRESHOLD_PCT = 15
        private const val WAKELOCK_TIMEOUT_MS = 4 * 60 * 60 * 1000L

        @Volatile
        var instance: DutyHarService? = null

        @Volatile
        var snapshotListener: ((Map<String, Any?>) -> Unit)? = null

        private var cachedFallbackSnapshot: Map<String, Any?> = mapOf(
            "running" to false,
            "mode" to Mode.OFF.wire,
            "effectiveMode" to Mode.OFF.wire,
            "activity" to "UNKNOWN",
            "confidence" to 0.0,
            "gpsAvailable" to false,
            "burstActive" to false,
            "nextBurstInS" to 0,
            "bufferedSamples" to 0,
            "predictionCount" to 0,
            "inferenceMs" to 0.0,
            "batteryPct" to -1,
            "isCharging" to false,
            "sensorHealth" to "OFF",
            "status" to "idle",
        )

        fun getCurrentSnapshot(): Map<String, Any?> {
            return instance?.buildSnapshot() ?: cachedFallbackSnapshot
        }

        fun feedExternalGps(tMs: Double, accuracyM: Double, lat: Double, lon: Double) {
            instance?.onExternalGps(tMs, accuracyM, lat, lon)
        }
    }

    private lateinit var sensorManager: SensorManager
    private lateinit var powerManager: PowerManager
    private var locationManager: LocationManager? = null
    private var gpsListener: LocationListener? = null
    private var wakeLock: PowerManager.WakeLock? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private val serviceRunning = AtomicBoolean(false)
    private val sensorsRegistered = AtomicBoolean(false)
    private val burstActive = AtomicBoolean(false)
    private val predictionCount = AtomicInteger(0)

    private var workerExecutor: ScheduledExecutorService? = null
    @Volatile private var predictor: HarLivePredictor? = null
    @Volatile private var currentMode: Mode = Mode.OFF
    @Volatile private var harStatus: String = "idle"
    @Volatile private var sensorHealth: String = "OFF"
    @Volatile private var batteryPct: Int = -1
    @Volatile private var isCharging: Boolean = false
    @Volatile private var nextBurstAtElapsedMs: Long = 0L

    private var hasAccel = false
    private var hasGyro = false
    private var startWallMs: Long = 0L
    private var startElapsedNs: Long = 0L

    private val tickRunnable = object : Runnable {
        override fun run() {
            if (!serviceRunning.get()) return
            sampleBattery()
            evaluateEngineState()
            emitSnapshot()
            mainHandler.postDelayed(this, 2000L)
        }
    }

    private val startBurstRunnable = object : Runnable {
        override fun run() {
            if (!serviceRunning.get() || currentMode != Mode.PATROL_BURST) return
            if (isCharging) {
                startContinuousSensors()
                return
            }
            if (isBatteryPaused()) {
                stopSensors()
                burstActive.set(false)
                nextBurstAtElapsedMs = SystemClock.elapsedRealtime() + BURST_INTERVAL_MS
                mainHandler.postDelayed(this, BURST_INTERVAL_MS)
                emitSnapshot()
                return
            }
            beginBurst()
        }
    }

    private val endBurstRunnable = object : Runnable {
        override fun run() {
            if (!serviceRunning.get() || currentMode != Mode.PATROL_BURST) return
            if (isCharging) {
                // Upgraded to continuous while charging.
                return
            }
            burstActive.set(false)
            stopSensors()
            harStatus = if (predictor?.latestPrediction != null) "sleeping" else "buffering"
            val sleepMs = max(1_000L, BURST_INTERVAL_MS - BURST_DURATION_MS)
            nextBurstAtElapsedMs = SystemClock.elapsedRealtime() + sleepMs
            mainHandler.removeCallbacks(startBurstRunnable)
            mainHandler.postDelayed(startBurstRunnable, sleepMs)
            emitSnapshot()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        sensorManager = getSystemService(Context.SENSOR_SERVICE) as SensorManager
        powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
        hasAccel = sensorManager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) != null
        hasGyro = sensorManager.getDefaultSensor(Sensor.TYPE_GYROSCOPE) != null
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_SET_MODE) {
            val targetMode = Mode.parse(intent.getStringExtra(EXTRA_MODE))
            if (targetMode == Mode.OFF) {
                stopHarService()
                return START_NOT_STICKY
            }
            applyMode(targetMode)
        }
        return START_STICKY
    }

    override fun onDestroy() {
        stopHarServiceInternal()
        if (instance === this) {
            instance = null
        }
        super.onDestroy()
    }

    private fun applyMode(targetMode: Mode) {
        val modeChanged = currentMode != targetMode
        currentMode = targetMode
        sampleBattery()

        if (!serviceRunning.getAndSet(true)) {
            startWallMs = System.currentTimeMillis()
            startElapsedNs = SystemClock.elapsedRealtimeNanos()
            promoteToForeground()
            startFallbackGps()
            initModelAndWorker()
            mainHandler.postDelayed(tickRunnable, 2000L)
        } else {
            updateNotification()
        }

        if (modeChanged || !sensorsRegistered.get()) {
            mainHandler.removeCallbacks(startBurstRunnable)
            mainHandler.removeCallbacks(endBurstRunnable)
            burstActive.set(false)
            evaluateEngineState(forceRestartBurst = true)
        }

        emitSnapshot()
    }

    private fun promoteToForeground() {
        val notif = buildNotification()
        val hasFine = checkSelfPermissionCompat(Manifest.permission.ACCESS_FINE_LOCATION)
        val hasCoarse = checkSelfPermissionCompat(Manifest.permission.ACCESS_COARSE_LOCATION)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && (hasFine || hasCoarse)) {
                startForeground(
                    NOTIFICATION_ID,
                    notif,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION,
                )
            } else {
                startForeground(NOTIFICATION_ID, notif)
            }
        } catch (_: SecurityException) {
            // Do not crash if location permission was revoked right before start.
            stopHarService()
        }
    }

    private fun initModelAndWorker() {
        if (!hasAccel || !hasGyro) {
            sensorHealth = "MISSING"
            harStatus = "missing_sensors"
            emitSnapshot()
            return
        }

        sensorHealth = "OK"
        harStatus = "loading"
        val exec = Executors.newSingleThreadScheduledExecutor { r ->
            Thread(r, "MobileHarWorker").apply { isDaemon = true }
        }
        workerExecutor = exec
        exec.execute {
            try {
                val model = HarModelCache.getOrLoad(applicationContext)
                if (!serviceRunning.get()) return@execute
                predictor = HarLivePredictor(model) {
                    predictionCount.incrementAndGet()
                    harStatus = if (currentMode == Mode.PATROL_BURST && !isCharging && !burstActive.get()) {
                        "sleeping"
                    } else {
                        "active"
                    }
                    emitSnapshot()
                }
                harStatus = "buffering"
                mainHandler.post {
                    if (serviceRunning.get()) {
                        evaluateEngineState(forceRestartBurst = true)
                        emitSnapshot()
                    }
                }
                exec.scheduleWithFixedDelay({
                    if (!serviceRunning.get()) return@scheduleWithFixedDelay
                    try {
                        val p = predictor ?: return@scheduleWithFixedDelay
                        if (sensorsRegistered.get()) {
                            p.processPending()
                            if (p.lastSkipReason == "sensor_gap") {
                                harStatus = "gap"
                            }
                        } else {
                            p.pruneOldGps(System.currentTimeMillis().toDouble())
                        }
                    } catch (_: Exception) {
                        sensorHealth = "DEGRADED"
                        harStatus = "error"
                        emitSnapshot()
                    }
                }, 250L, 250L, TimeUnit.MILLISECONDS)
            } catch (_: Exception) {
                sensorHealth = "DEGRADED"
                harStatus = "model_error"
                emitSnapshot()
            }
        }
    }

    private fun isBatteryPaused(): Boolean {
        return batteryPct in 0..BATTERY_PAUSE_THRESHOLD_PCT && !isCharging
    }

    private fun evaluateEngineState(forceRestartBurst: Boolean = false) {
        if (!serviceRunning.get()) return

        if (!hasAccel || !hasGyro) {
            sensorHealth = "MISSING"
            stopSensors()
            releaseWakeLock()
            return
        }

        if (harStatus == "model_error") {
            sensorHealth = "DEGRADED"
            stopSensors()
            releaseWakeLock()
            return
        }

        if (isBatteryPaused()) {
            sensorHealth = "BATTERY_LOW_PAUSED"
            harStatus = "battery_low_paused"
            burstActive.set(false)
            mainHandler.removeCallbacks(startBurstRunnable)
            mainHandler.removeCallbacks(endBurstRunnable)
            stopSensors()
            releaseWakeLock()
            return
        } else if (sensorHealth == "BATTERY_LOW_PAUSED") {
            sensorHealth = "OK"
            harStatus = "buffering"
        }

        val wantContinuous = currentMode == Mode.OPERATION_CONTINUOUS ||
            (currentMode == Mode.PATROL_BURST && isCharging)

        if (wantContinuous) {
            mainHandler.removeCallbacks(startBurstRunnable)
            mainHandler.removeCallbacks(endBurstRunnable)
            burstActive.set(false)
            nextBurstAtElapsedMs = 0L
            acquireWakeLock()
            startContinuousSensors()
        } else if (currentMode == Mode.PATROL_BURST) {
            releaseWakeLock()
            if (forceRestartBurst || (!burstActive.get() && nextBurstAtElapsedMs == 0L)) {
                mainHandler.removeCallbacks(startBurstRunnable)
                mainHandler.removeCallbacks(endBurstRunnable)
                beginBurst()
            }
        }
    }

    private fun beginBurst() {
        if (!serviceRunning.get() || isBatteryPaused() || !hasAccel || !hasGyro) return
        predictor?.resetMotionBuffer()
        burstActive.set(true)
        nextBurstAtElapsedMs = 0L
        harStatus = "burst_buffering"
        registerImuSensors()
        mainHandler.removeCallbacks(endBurstRunnable)
        mainHandler.postDelayed(endBurstRunnable, BURST_DURATION_MS)
        emitSnapshot()
    }

    private fun startContinuousSensors() {
        if (!sensorsRegistered.get()) {
            predictor?.resetMotionBuffer()
            harStatus = "buffering"
            registerImuSensors()
        }
    }

    private fun registerImuSensors() {
        if (sensorsRegistered.get() || !hasAccel || !hasGyro) return
        val accel = sensorManager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return
        val gyro = sensorManager.getDefaultSensor(Sensor.TYPE_GYROSCOPE) ?: return
        sensorManager.registerListener(this, accel, 10_000, 0)
        sensorManager.registerListener(this, gyro, 10_000, 0)
        sensorsRegistered.set(true)
    }

    private fun stopSensors() {
        if (!sensorsRegistered.getAndSet(false)) return
        try {
            sensorManager.unregisterListener(this)
        } catch (_: Exception) {}
    }

    private fun startFallbackGps() {
        val hasFine = checkSelfPermissionCompat(Manifest.permission.ACCESS_FINE_LOCATION)
        val hasCoarse = checkSelfPermissionCompat(Manifest.permission.ACCESS_COARSE_LOCATION)
        if (!hasFine && !hasCoarse) return

        try {
            locationManager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
            gpsListener = object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    val tMs = elapsedNsToEpochMsDouble(location.elapsedRealtimeNanos)
                    predictor?.onGps(tMs, location.accuracy.toDouble(), location.latitude, location.longitude)
                }

                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
                override fun onProviderEnabled(provider: String) {}
                override fun onProviderDisabled(provider: String) {}
            }
            if (locationManager?.isProviderEnabled(LocationManager.GPS_PROVIDER) == true) {
                locationManager?.requestLocationUpdates(
                    LocationManager.GPS_PROVIDER,
                    3_000L,
                    0f,
                    gpsListener!!,
                    Looper.getMainLooper(),
                )
            }
        } catch (_: Exception) {}
    }

    private fun stopFallbackGps() {
        try {
            gpsListener?.let { locationManager?.removeUpdates(it) }
        } catch (_: Exception) {}
        gpsListener = null
    }

    private fun onExternalGps(tMs: Double, accuracyM: Double, lat: Double, lon: Double) {
        if (!serviceRunning.get()) return
        predictor?.onGps(tMs, accuracyM, lat, lon)
    }

    private fun sampleBattery() {
        try {
            val intent = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: return
            val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
            if (level >= 0 && scale > 0) {
                batteryPct = ((level * 100f) / scale.toFloat()).toInt().coerceIn(0, 100)
            }
            val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
            val plugged = intent.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0)
            isCharging = plugged != 0 ||
                status == BatteryManager.BATTERY_STATUS_CHARGING ||
                status == BatteryManager.BATTERY_STATUS_FULL
        } catch (_: Exception) {}
    }

    private fun acquireWakeLock() {
        try {
            if (wakeLock == null) {
                wakeLock = powerManager.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "KochiTactical::OperationHarWakeLock",
                )
            }
            if (wakeLock?.isHeld != true) {
                wakeLock?.acquire(WAKELOCK_TIMEOUT_MS)
            }
        } catch (_: Exception) {}
    }

    private fun releaseWakeLock() {
        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
        } catch (_: Exception) {}
    }

    private fun stopHarService() {
        stopHarServiceInternal()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }

    private fun stopHarServiceInternal() {
        serviceRunning.set(false)
        currentMode = Mode.OFF
        burstActive.set(false)
        nextBurstAtElapsedMs = 0L
        mainHandler.removeCallbacks(tickRunnable)
        mainHandler.removeCallbacks(startBurstRunnable)
        mainHandler.removeCallbacks(endBurstRunnable)
        stopSensors()
        stopFallbackGps()
        releaseWakeLock()
        workerExecutor?.shutdownNow()
        workerExecutor = null
        predictor = null
        harStatus = "idle"
        sensorHealth = "OFF"
        emitSnapshot()
    }

    private fun elapsedNsToEpochMsDouble(elapsedNs: Long): Double {
        return startWallMs.toDouble() + (elapsedNs - startElapsedNs).toDouble() / 1_000_000.0
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (!serviceRunning.get() || !sensorsRegistered.get()) return
        val tMs = elapsedNsToEpochMsDouble(event.timestamp)
        when (event.sensor.type) {
            Sensor.TYPE_ACCELEROMETER -> {
                predictor?.onAccel(tMs, event.values[0], event.values[1], event.values[2])
            }
            Sensor.TYPE_GYROSCOPE -> {
                predictor?.onGyro(tMs, event.values[0], event.values[1], event.values[2])
            }
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    private fun effectiveModeWire(): String {
        if (!serviceRunning.get()) return Mode.OFF.wire
        if (isBatteryPaused()) return "BATTERY_PAUSED"
        if (currentMode == Mode.PATROL_BURST && isCharging) return "PATROL_CHARGING_CONTINUOUS"
        return currentMode.wire
    }

    fun buildSnapshot(): Map<String, Any?> {
        val p = predictor
        val latest = p?.latestPrediction
        val nextBurstInS = if (currentMode == Mode.PATROL_BURST && !isCharging && !burstActive.get() && nextBurstAtElapsedMs > 0L) {
            ((nextBurstAtElapsedMs - SystemClock.elapsedRealtime()) / 1000L).coerceAtLeast(0L).toInt()
        } else {
            0
        }
        val activityWire = latest?.smoothedActivity?.uppercase() ?: "UNKNOWN"
        val map = mapOf(
            "running" to serviceRunning.get(),
            "mode" to currentMode.wire,
            "effectiveMode" to effectiveModeWire(),
            "activity" to activityWire,
            "confidence" to (latest?.confidence ?: 0.0),
            "gpsAvailable" to (latest?.gpsAvailable ?: false),
            "burstActive" to burstActive.get(),
            "nextBurstInS" to nextBurstInS,
            "bufferedSamples" to (p?.bufferedSamples100Hz ?: 0),
            "predictionCount" to predictionCount.get(),
            "inferenceMs" to (latest?.inferenceMs ?: 0.0),
            "batteryPct" to batteryPct,
            "isCharging" to isCharging,
            "sensorHealth" to sensorHealth,
            "status" to harStatus,
        )
        cachedFallbackSnapshot = map
        return map
    }

    private fun emitSnapshot() {
        val snap = buildSnapshot()
        mainHandler.post {
            snapshotListener?.invoke(snap)
        }
    }

    private fun checkSelfPermissionCompat(permission: String): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Duty Telemetry & Movement Status",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Keeps officer GPS and movement status active during patrol and operations."
            }
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.createNotificationChannel(channel)
        }
    }

    private fun buildNotification(): Notification {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val contentIntent = launchIntent?.let {
            PendingIntent.getActivity(this, 0, it, flags)
        }
        val subtitle = when (currentMode) {
            Mode.OPERATION_CONTINUOUS -> "Active Operation • Live GPS & Movement"
            Mode.PATROL_BURST -> if (isCharging) {
                "Patrolling (Charging) • Continuous Movement"
            } else {
                "Patrolling • Duty-Cycled Movement (15s / 60s)"
            }
            Mode.OFF -> "Standby"
        }

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        builder
            .setContentTitle("Kochi Field Officer On Duty")
            .setContentText(subtitle)
            .setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setOngoing(true)
        if (contentIntent != null) {
            builder.setContentIntent(contentIntent)
        }
        return builder.build()
    }

    private fun updateNotification() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(NOTIFICATION_ID, buildNotification())
    }
}
