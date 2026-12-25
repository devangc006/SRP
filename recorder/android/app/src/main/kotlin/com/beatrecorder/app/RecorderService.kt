package com.beatrecorder.app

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
import android.os.StatFs
import android.os.SystemClock
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.location.ActivityRecognition
import com.google.android.gms.location.ActivityRecognitionClient
import com.google.android.gms.location.FusedLocationProviderClient
import com.google.android.gms.location.LocationCallback
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationResult
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedWriter
import java.io.File
import java.io.FileWriter
import java.util.Locale
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.sqrt

class RecorderService : Service(), SensorEventListener {

    companion object {
        const val ACTION_START = "com.beatrecorder.app.ACTION_START"
        const val ACTION_STOP = "com.beatrecorder.app.ACTION_STOP"
        const val EXTRA_SESSION_DIR = "sessionDir"
        const val EXTRA_API_ENABLED = "apiEnabled"
        const val EXTRA_LIVE_HAR_ENABLED = "liveHarEnabled"
        const val CHANNEL_ID = "beat_recorder_channel"
        const val NOTIFICATION_ID = 1001

        @Volatile
        var instance: RecorderService? = null

        @Volatile
        var statusListener: ((Map<String, Any?>) -> Unit)? = null

        fun isServiceRunning(): Boolean = instance?.isRecording?.get() == true

        fun onActivityRecognitionUpdate(elapsedNs: Long, confidences: IntArray) {
            instance?.handleActivityRecognition(elapsedNs, confidences)
        }
    }

    private val isRecording = AtomicBoolean(false)
    private val writerRunning = AtomicBoolean(false)

    private lateinit var sensorManager: SensorManager
    private lateinit var powerManager: PowerManager
    private var wakeLock: PowerManager.WakeLock? = null

    private var fusedLocationClient: FusedLocationProviderClient? = null
    private var fusedLocationCallback: LocationCallback? = null
    private var locationManager: LocationManager? = null
    private var gpsLocationListener: LocationListener? = null
    private var activityClient: ActivityRecognitionClient? = null
    private var activityPendingIntent: PendingIntent? = null

    private var sessionDir: File? = null
    private var rawDir: File? = null
    private var apiModuleEnabled: Boolean = false
    private var liveHarEnabled: Boolean = true

    private var harExecutor: ScheduledExecutorService? = null
    @Volatile private var harPredictor: HarLivePredictor? = null
    @Volatile private var harStatus: String = "disabled"
    private val harPredictionCount = AtomicInteger(0)

    private var startWallMs: Long = 0L
    private var startElapsedNs: Long = 0L

    // Queues for lock-free sensor callbacks
    private val accelQueue = ConcurrentLinkedQueue<String>()
    private val gyroQueue = ConcurrentLinkedQueue<String>()
    private val magQueue = ConcurrentLinkedQueue<String>()
    private val rotQueue = ConcurrentLinkedQueue<String>()
    private val gravityQueue = ConcurrentLinkedQueue<String>()
    private val linearAccQueue = ConcurrentLinkedQueue<String>()
    private val pressureQueue = ConcurrentLinkedQueue<String>()
    private val gpsQueue = ConcurrentLinkedQueue<String>()
    private val batteryQueue = ConcurrentLinkedQueue<String>()
    private val labelQueue = ConcurrentLinkedQueue<String>()
    private val activityQueue = ConcurrentLinkedQueue<String>()
    private val predictionQueue = ConcurrentLinkedQueue<String>()

    private var writerThread: Thread? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    // Live metrics
    private val accelCount1s = AtomicInteger(0)
    private val gyroCount1s = AtomicInteger(0)
    private val gpsFixCount = AtomicInteger(0)
    private val lastGpsFixMs = AtomicLong(0L)
    @Volatile private var lastGpsAccuracy: Double = -1.0
    @Volatile private var currentBatteryPercent: Int = -1
    @Volatile private var currentBatteryTempC: Double = 0.0
    private var lowRateSeconds = 0
    private var stoppedFromNotification = false
    private var batteryCriticalStop = false
    private var apiStatus = "disabled"
    private val batterySampleCount = AtomicInteger(0)
    private val activitySampleCount = AtomicInteger(0)

    private val statusRunnable = object : Runnable {
        override fun run() {
            if (!isRecording.get()) return
            emitStatus()
            mainHandler.postDelayed(this, 1000L)
        }
    }

    private val batteryRunnable = object : Runnable {
        override fun run() {
            if (!isRecording.get()) return
            sampleBattery(forceLog = true)
            mainHandler.postDelayed(this, 60_000L)
        }
    }

    private val batterySafetyRunnable = object : Runnable {
        override fun run() {
            if (!isRecording.get()) return
            sampleBattery(forceLog = false)
            if (currentBatteryPercent in 0..3) {
                batteryCriticalStop = true
                sampleBattery(forceLog = true)
                stopSession()
                return
            }
            mainHandler.postDelayed(this, 10_000L)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        sensorManager = getSystemService(Context.SENSOR_SERVICE) as SensorManager
        powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                if (isRecording.get()) return START_STICKY
                val path = intent.getStringExtra(EXTRA_SESSION_DIR) ?: return START_NOT_STICKY
                apiModuleEnabled = intent.getBooleanExtra(EXTRA_API_ENABLED, false)
                liveHarEnabled = intent.getBooleanExtra(EXTRA_LIVE_HAR_ENABLED, true)
                startSession(File(path))
            }
            ACTION_STOP -> {
                stoppedFromNotification = true
                stopSession()
            }
        }
        return START_STICKY
    }

    private fun startSession(dir: File) {
        sessionDir = dir
        rawDir = File(dir, "raw").apply { mkdirs() }

        startWallMs = System.currentTimeMillis()
        startElapsedNs = SystemClock.elapsedRealtimeNanos()

        batteryCriticalStop = false
        batterySampleCount.set(0)
        activitySampleCount.set(0)
        harPredictionCount.set(0)
        apiStatus = if (apiModuleEnabled) "starting" else "disabled"
        harStatus = if (liveHarEnabled) "loading" else "disabled"

        // Capture start battery sample and write to queue immediately
        sampleBattery(forceLog = true)
        updateMetaJsonOnStart()

        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }

        wakeLock = powerManager.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "BeatRecorder::RecordingWakeLock"
        ).apply {
            acquire(4 * 60 * 60 * 1000L) // up to 4 hours safety timeout
        }

        isRecording.set(true)
        stoppedFromNotification = false
        lowRateSeconds = 0
        gpsFixCount.set(0)
        lastGpsFixMs.set(startWallMs)
        lastGpsAccuracy = -1.0

        startWriterThread()
        registerSensors()
        startLocationUpdates()
        if (apiModuleEnabled) {
            startActivityRecognition()
        }
        if (liveHarEnabled) {
            startLiveHar()
        }

        mainHandler.postDelayed(statusRunnable, 1000L)
        mainHandler.postDelayed(batteryRunnable, 60_000L)
        mainHandler.postDelayed(batterySafetyRunnable, 10_000L)
        emitStatus()
    }

    fun stopSession() {
        if (!isRecording.getAndSet(false)) return

        mainHandler.removeCallbacks(statusRunnable)
        mainHandler.removeCallbacks(batteryRunnable)
        mainHandler.removeCallbacks(batterySafetyRunnable)

        try {
            sensorManager.unregisterListener(this)
        } catch (_: Exception) {}

        stopLocationUpdates()
        stopActivityRecognition()
        stopLiveHar()
        sampleBattery(forceLog = true)

        writerRunning.set(false)
        try {
            writerThread?.join(5000L)
        } catch (_: InterruptedException) {}

        updateMetaJsonOnStop()

        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
        } catch (_: Exception) {}

        emitFinalStatus()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }

    fun logLabelEvent(
        event: String,
        coarse: Int,
        fine: Int,
        traffic: Int,
        road: Int,
        condition: String,
        note: String
    ) {
        if (!isRecording.get()) return
        val tMs = elapsedNsToEpochMs(SystemClock.elapsedRealtimeNanos())
        val safeCondition = condition.replace(",", ";").replace("\n", " ")
        val safeNote = note.replace(",", ";").replace("\n", " ")
        labelQueue.add("$tMs,$event,$coarse,$fine,$traffic,$road,$safeCondition,$safeNote")
    }

    fun getCurrentState(): Map<String, Any?> {
        return buildStatusMap(stoppedFromNotification = false, resetHz = false)
    }

    private fun elapsedNsToEpochMs(elapsedNs: Long): Long {
        return startWallMs + (elapsedNs - startElapsedNs) / 1_000_000L
    }

    private fun elapsedNsToEpochMsDouble(elapsedNs: Long): Double {
        return startWallMs.toDouble() + (elapsedNs - startElapsedNs).toDouble() / 1_000_000.0
    }

    private fun startLiveHar() {
        val exec = Executors.newSingleThreadScheduledExecutor { r ->
            Thread(r, "BeatRecorderHar").apply { isDaemon = true }
        }
        harExecutor = exec
        exec.execute {
            try {
                val model = HarModelCache.getOrLoad(applicationContext)
                if (!isRecording.get()) return@execute
                harPredictor = HarLivePredictor(model) { pred ->
                    harPredictionCount.incrementAndGet()
                    harStatus = "active"
                    predictionQueue.add(
                        String.format(
                            Locale.US,
                            "%d,%d,%s,%s,%.4f,%.4f,%.4f,%.4f,%.2f",
                            pred.windowIndex,
                            pred.tMidMs,
                            pred.rawActivity,
                            pred.smoothedActivity,
                            pred.confidence,
                            pred.probaStill,
                            pred.probaWalk,
                            pred.probaVehicle,
                            pred.inferenceMs,
                        )
                    )
                    mainHandler.post {
                        if (isRecording.get()) emitStatus(resetHz = false)
                    }
                }
                harStatus = "buffering"
                mainHandler.post {
                    if (isRecording.get()) emitStatus(resetHz = false)
                }
                exec.scheduleWithFixedDelay({
                    if (!isRecording.get()) return@scheduleWithFixedDelay
                    try {
                        val p = harPredictor ?: return@scheduleWithFixedDelay
                        p.processPending()
                        if (p.lastSkipReason == "sensor_gap") {
                            harStatus = "gap"
                        }
                    } catch (e: Exception) {
                        harStatus = "error:${e.javaClass.simpleName}"
                    }
                }, 250L, 250L, TimeUnit.MILLISECONDS)
            } catch (e: Exception) {
                harStatus = "error:${e.message ?: e.javaClass.simpleName}"
            }
        }
    }

    private fun stopLiveHar() {
        harExecutor?.shutdownNow()
        harExecutor = null
        harPredictor = null
    }

    private fun registerSensors() {
        val types = listOf(
            Sensor.TYPE_ACCELEROMETER,
            Sensor.TYPE_GYROSCOPE,
            Sensor.TYPE_MAGNETIC_FIELD,
            Sensor.TYPE_ROTATION_VECTOR,
            Sensor.TYPE_GRAVITY,
            Sensor.TYPE_LINEAR_ACCELERATION,
            Sensor.TYPE_PRESSURE
        )
        for (type in types) {
            val sensor = sensorManager.getDefaultSensor(type)
            if (sensor != null) {
                sensorManager.registerListener(this, sensor, 10_000, 0)
            }
        }
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (!isRecording.get()) return
        val ts = event.timestamp
        when (event.sensor.type) {
            Sensor.TYPE_ACCELEROMETER -> {
                accelCount1s.incrementAndGet()
                harPredictor?.onAccel(
                    elapsedNsToEpochMsDouble(ts),
                    event.values[0], event.values[1], event.values[2]
                )
                accelQueue.add(
                    String.format(
                        Locale.US,
                        "%d,%.6f,%.6f,%.6f",
                        ts, event.values[0], event.values[1], event.values[2]
                    )
                )
            }
            Sensor.TYPE_GYROSCOPE -> {
                gyroCount1s.incrementAndGet()
                harPredictor?.onGyro(
                    elapsedNsToEpochMsDouble(ts),
                    event.values[0], event.values[1], event.values[2]
                )
                gyroQueue.add(
                    String.format(
                        Locale.US,
                        "%d,%.6f,%.6f,%.6f",
                        ts, event.values[0], event.values[1], event.values[2]
                    )
                )
            }
            Sensor.TYPE_MAGNETIC_FIELD -> {
                magQueue.add(
                    String.format(
                        Locale.US,
                        "%d,%.4f,%.4f,%.4f",
                        ts, event.values[0], event.values[1], event.values[2]
                    )
                )
            }
            Sensor.TYPE_ROTATION_VECTOR -> {
                val x = event.values[0]
                val y = event.values[1]
                val z = event.values[2]
                val w = if (event.values.size >= 4) {
                    event.values[3]
                } else {
                    val t = 1.0f - (x * x + y * y + z * z)
                    if (t > 0f) sqrt(t.toDouble()).toFloat() else 0f
                }
                rotQueue.add(
                    String.format(Locale.US, "%d,%.6f,%.6f,%.6f,%.6f", ts, w, x, y, z)
                )
            }
            Sensor.TYPE_GRAVITY -> {
                gravityQueue.add(
                    String.format(
                        Locale.US,
                        "%d,%.6f,%.6f,%.6f",
                        ts, event.values[0], event.values[1], event.values[2]
                    )
                )
            }
            Sensor.TYPE_LINEAR_ACCELERATION -> {
                linearAccQueue.add(
                    String.format(
                        Locale.US,
                        "%d,%.6f,%.6f,%.6f",
                        ts, event.values[0], event.values[1], event.values[2]
                    )
                )
            }
            Sensor.TYPE_PRESSURE -> {
                pressureQueue.add(
                    String.format(Locale.US, "%d,%.4f", ts, event.values[0])
                )
            }
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {
        // No-op
    }

    private fun startLocationUpdates() {
        val hasFine = ActivityCompat.checkSelfPermission(
            this, Manifest.permission.ACCESS_FINE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
        val hasCoarse = ActivityCompat.checkSelfPermission(
            this, Manifest.permission.ACCESS_COARSE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasFine && !hasCoarse) return

        val playAvailable = GoogleApiAvailability.getInstance()
            .isGooglePlayServicesAvailable(this) == ConnectionResult.SUCCESS

        if (playAvailable) {
            try {
                fusedLocationClient = LocationServices.getFusedLocationProviderClient(this)
                val req = LocationRequest.Builder(Priority.PRIORITY_HIGH_ACCURACY, 1000L)
                    .setMinUpdateIntervalMillis(500L)
                    .build()
                fusedLocationCallback = object : LocationCallback() {
                    override fun onLocationResult(result: LocationResult) {
                        for (loc in result.locations) {
                            recordLocation(loc)
                        }
                    }
                }
                fusedLocationClient?.requestLocationUpdates(
                    req,
                    fusedLocationCallback!!,
                    Looper.getMainLooper()
                )
                return
            } catch (_: Exception) {
                // Fall back to LocationManager
            }
        }

        try {
            locationManager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
            gpsLocationListener = object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    recordLocation(location)
                }
                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
                override fun onProviderEnabled(provider: String) {}
                override fun onProviderDisabled(provider: String) {}
            }
            if (locationManager?.isProviderEnabled(LocationManager.GPS_PROVIDER) == true) {
                locationManager?.requestLocationUpdates(
                    LocationManager.GPS_PROVIDER,
                    1000L,
                    0f,
                    gpsLocationListener!!,
                    Looper.getMainLooper()
                )
            }
        } catch (_: Exception) {}
    }

    private fun stopLocationUpdates() {
        try {
            fusedLocationCallback?.let { fusedLocationClient?.removeLocationUpdates(it) }
        } catch (_: Exception) {}
        try {
            gpsLocationListener?.let { locationManager?.removeUpdates(it) }
        } catch (_: Exception) {}
    }

    private fun recordLocation(loc: Location) {
        if (!isRecording.get()) return
        val tMs = elapsedNsToEpochMs(loc.elapsedRealtimeNanos)
        val tMsDouble = elapsedNsToEpochMsDouble(loc.elapsedRealtimeNanos)
        val acc = loc.accuracy.toDouble()
        val lat = loc.latitude
        val lon = loc.longitude
        harPredictor?.onGps(tMsDouble, acc, lat, lon)
        val alt = loc.altitude
        val hasSpeed = loc.hasSpeed()
        val speed = if (hasSpeed) loc.speed.toDouble() else 0.0
        val hasSpeedAcc = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) loc.hasSpeedAccuracy() else false
        val speedAcc = if (hasSpeedAcc && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            loc.speedAccuracyMetersPerSecond.toDouble()
        } else 0.0
        val hasBearing = loc.hasBearing()
        val bearing = if (hasBearing) loc.bearing.toDouble() else 0.0

        gpsFixCount.incrementAndGet()
        lastGpsFixMs.set(System.currentTimeMillis())
        lastGpsAccuracy = acc

        gpsQueue.add(
            String.format(
                Locale.US,
                "%d,%.2f,%.7f,%.7f,%.2f,%.3f,%.3f,%.2f,%d,%d,%d",
                tMs, acc, lat, lon, alt, speed, speedAcc, bearing,
                if (hasSpeed) 1 else 0,
                if (hasSpeedAcc) 1 else 0,
                if (hasBearing) 1 else 0
            )
        )
    }

    private fun startActivityRecognition() {
        val playAvailable = GoogleApiAvailability.getInstance()
            .isGooglePlayServicesAvailable(this) == ConnectionResult.SUCCESS
        if (!playAvailable) {
            apiStatus = "play_services_unavailable"
            return
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val granted = ActivityCompat.checkSelfPermission(
                this, Manifest.permission.ACTIVITY_RECOGNITION
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) {
                apiStatus = "permission_denied"
                return
            }
        }

        try {
            activityClient = ActivityRecognition.getClient(this)
            val intent = Intent(this, ActivityRecognitionReceiver::class.java).apply {
                setPackage(packageName)
            }
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            activityPendingIntent = PendingIntent.getBroadcast(this, 2001, intent, flags)
            activityClient?.requestActivityUpdates(5000L, activityPendingIntent!!)
                ?.addOnSuccessListener {
                    apiStatus = "active"
                }
                ?.addOnFailureListener { e ->
                    apiStatus = "error:${e.javaClass.simpleName}"
                }
        } catch (e: Exception) {
            apiStatus = "exception:${e.javaClass.simpleName}"
        }
    }

    private fun stopActivityRecognition() {
        try {
            activityPendingIntent?.let { activityClient?.removeActivityUpdates(it) }
        } catch (_: Exception) {}
    }

    private fun handleActivityRecognition(elapsedNs: Long, c: IntArray) {
        if (!isRecording.get()) return
        val tMs = elapsedNsToEpochMs(elapsedNs)
        activitySampleCount.incrementAndGet()
        activityQueue.add("$tMs,${c[0]},${c[1]},${c[2]},${c[3]},${c[4]},${c[5]},${c[6]},${c[7]}")
    }

    private fun sampleBattery(forceLog: Boolean = false) {
        val intent = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
        val tempTenths = intent?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0) ?: 0

        val pct = if (level >= 0 && scale > 0) (level * 100) / scale else -1
        val tempC = tempTenths / 10.0
        currentBatteryPercent = pct
        currentBatteryTempC = tempC

        if (forceLog || isRecording.get()) {
            val tMs = elapsedNsToEpochMs(SystemClock.elapsedRealtimeNanos())
            batterySampleCount.incrementAndGet()
            batteryQueue.add(String.format(Locale.US, "%d,%d,%.1f", tMs, pct, tempC))
        }
    }

    private fun startWriterThread() {
        val dir = rawDir ?: return
        writerRunning.set(true)
        writerThread = Thread {
            val writers = mapOf(
                accelQueue to BufferedWriter(FileWriter(File(dir, "accel.csv"), true), 32768),
                gyroQueue to BufferedWriter(FileWriter(File(dir, "gyro.csv"), true), 32768),
                magQueue to BufferedWriter(FileWriter(File(dir, "mag.csv"), true), 16384),
                rotQueue to BufferedWriter(FileWriter(File(dir, "rot.csv"), true), 16384),
                gravityQueue to BufferedWriter(FileWriter(File(dir, "gravity.csv"), true), 16384),
                linearAccQueue to BufferedWriter(FileWriter(File(dir, "linear_acc.csv"), true), 16384),
                pressureQueue to BufferedWriter(FileWriter(File(dir, "pressure.csv"), true), 8192),
                gpsQueue to BufferedWriter(FileWriter(File(dir, "gps.csv"), true), 8192),
                batteryQueue to BufferedWriter(FileWriter(File(dir, "battery.csv"), true), 4096),
                labelQueue to BufferedWriter(FileWriter(File(dir, "labels_events.csv"), true), 4096),
                activityQueue to BufferedWriter(FileWriter(File(dir, "activity.csv"), true), 4096),
                predictionQueue to BufferedWriter(FileWriter(File(dir, "predictions.csv"), true), 4096)
            )

            try {
                while (writerRunning.get() || hasAnyPendingData()) {
                    var wroteAny = false
                    for ((queue, writer) in writers) {
                        while (true) {
                            val line = queue.poll() ?: break
                            writer.write(line)
                            writer.newLine()
                            wroteAny = true
                        }
                    }
                    for (writer in writers.values) {
                        writer.flush()
                    }
                    if (!wroteAny && writerRunning.get()) {
                        Thread.sleep(500L)
                    } else if (writerRunning.get()) {
                        Thread.sleep(250L)
                    }
                }
            } catch (_: InterruptedException) {
            } finally {
                for ((queue, writer) in writers) {
                    try {
                        while (true) {
                            val line = queue.poll() ?: break
                            writer.write(line)
                            writer.newLine()
                        }
                        writer.flush()
                        writer.close()
                    } catch (_: Exception) {}
                }
            }
        }.apply {
            name = "BeatRecorderWriter"
            start()
        }
    }

    private fun hasAnyPendingData(): Boolean {
        return accelQueue.isNotEmpty() ||
            gyroQueue.isNotEmpty() ||
            magQueue.isNotEmpty() ||
            rotQueue.isNotEmpty() ||
            gravityQueue.isNotEmpty() ||
            linearAccQueue.isNotEmpty() ||
            pressureQueue.isNotEmpty() ||
            gpsQueue.isNotEmpty() ||
            batteryQueue.isNotEmpty() ||
            labelQueue.isNotEmpty() ||
            activityQueue.isNotEmpty() ||
            predictionQueue.isNotEmpty()
    }

    private fun updateMetaJsonOnStart() {
        val metaFile = File(rawDir, "meta.json")
        val json = if (metaFile.exists()) {
            JSONObject(metaFile.readText())
        } else {
            JSONObject()
        }
        json.put("startWallMs", startWallMs)
        json.put("startElapsedNs", startElapsedNs)
        json.put("batteryStart", currentBatteryPercent)
        json.put("sessionCompleted", false)
        json.put("sensors", collectSensorsJson())
        metaFile.writeText(json.toString(2))
    }

    private fun updateMetaJsonOnStop() {
        val dir = rawDir ?: return
        val metaFile = File(dir, "meta.json")
        if (!metaFile.exists()) return
        try {
            val json = JSONObject(metaFile.readText())
            json.put("endWallMs", System.currentTimeMillis())
            json.put("batteryEnd", currentBatteryPercent)
            json.put("batterySampleCount", batterySampleCount.get())
            json.put("activitySampleCount", activitySampleCount.get())
            json.put("harPredictionCount", harPredictionCount.get())
            json.put("apiModuleStatus", apiStatus)
            json.put("harModuleStatus", harStatus)
            json.put("batteryCriticalStop", batteryCriticalStop)
            json.put("sessionCompleted", true)
            metaFile.writeText(json.toString(2))
        } catch (_: Exception) {}
    }

    private fun collectSensorsJson(): JSONArray {
        val arr = JSONArray()
        val types = listOf(
            Sensor.TYPE_ACCELEROMETER,
            Sensor.TYPE_GYROSCOPE,
            Sensor.TYPE_MAGNETIC_FIELD,
            Sensor.TYPE_ROTATION_VECTOR,
            Sensor.TYPE_GRAVITY,
            Sensor.TYPE_LINEAR_ACCELERATION,
            Sensor.TYPE_PRESSURE
        )
        for (type in types) {
            val s = sensorManager.getDefaultSensor(type) ?: continue
            val obj = JSONObject()
            obj.put("type", s.stringType)
            obj.put("name", s.name)
            obj.put("vendor", s.vendor)
            obj.put("resolution", s.resolution.toDouble())
            obj.put("maxRange", s.maximumRange.toDouble())
            obj.put("minDelayUs", s.minDelay)
            arr.put(obj)
        }
        return arr
    }

    private fun getFreeStorageBytes(): Long {
        return try {
            val path = sessionDir ?: filesDir
            val stat = StatFs(path.absolutePath)
            stat.availableBytes
        } catch (_: Exception) {
            -1L
        }
    }

    @Volatile private var lastAccelHz = 0
    @Volatile private var lastGyroHz = 0

    private fun emitStatus(resetHz: Boolean = true) {
        statusListener?.invoke(buildStatusMap(stoppedFromNotification = false, resetHz = resetHz))
    }

    private fun emitFinalStatus() {
        statusListener?.invoke(buildStatusMap(stoppedFromNotification = stoppedFromNotification, resetHz = false))
    }

    private fun buildStatusMap(stoppedFromNotification: Boolean, resetHz: Boolean = true): Map<String, Any?> {
        val accelHz = if (resetHz) {
            accelCount1s.getAndSet(0).also { lastAccelHz = it }
        } else {
            lastAccelHz
        }
        val gyroHz = if (resetHz) {
            gyroCount1s.getAndSet(0).also { lastGyroHz = it }
        } else {
            lastGyroHz
        }
        val elapsedMs = if (startWallMs > 0) max(0L, System.currentTimeMillis() - startWallMs) else 0L

        if (resetHz) {
            if (accelHz < 90 || gyroHz < 90) {
                lowRateSeconds++
            } else {
                lowRateSeconds = 0
            }
        }

        val warnings = mutableListOf<String>()
        if (lowRateSeconds > 10) {
            warnings.add("low_sensor_rate")
        }
        val sinceGpsMs = System.currentTimeMillis() - lastGpsFixMs.get()
        if (sinceGpsMs > 60_000L) {
            warnings.add("no_gps_fix")
        }
        if (currentBatteryPercent in 0..14) {
            warnings.add("low_battery")
        }
        val freeBytes = getFreeStorageBytes()
        if (freeBytes in 0 until (200L * 1024L * 1024L)) {
            warnings.add("low_storage")
        }

        return mapOf(
            "isRecording" to isRecording.get(),
            "stoppedFromNotification" to stoppedFromNotification,
            "batteryCriticalStop" to batteryCriticalStop,
            "sessionDir" to sessionDir?.absolutePath,
            "elapsedMs" to elapsedMs,
            "accelHz" to accelHz,
            "gyroHz" to gyroHz,
            "hasGpsFix" to (lastGpsAccuracy >= 0 && sinceGpsMs < 10_000L),
            "gpsAccuracyM" to lastGpsAccuracy,
            "gpsFixCount" to gpsFixCount.get(),
            "batteryPercent" to currentBatteryPercent,
            "batteryTempC" to currentBatteryTempC,
            "freeStorageBytes" to freeBytes,
            "warnings" to warnings,
            "har" to mapOf(
                "enabled" to liveHarEnabled,
                "status" to harStatus,
                "bufferedSamples" to (harPredictor?.bufferedSamples100Hz ?: 0),
                "predictionCount" to harPredictionCount.get(),
                "latest" to harPredictor?.latestPrediction?.toMap(),
                "recent" to (harPredictor?.getRecentPredictions()?.map { it.toMap() } ?: emptyList<Map<String, Any>>()),
            ),
        )
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "BeatRecorder Active Session",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Keeps sensor recording active in the background"
            }
            val nm = getSystemService(NotificationManager::class.java)
            nm.createNotificationChannel(channel)
        }
    }

    private fun buildNotification(): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openPending = PendingIntent.getActivity(
            this,
            0,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val stopIntent = Intent(this, RecorderService::class.java).apply {
            action = ACTION_STOP
        }
        val stopPending = PendingIntent.getService(
            this,
            1,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("BeatRecorder")
            .setContentText("Recording, tap to open")
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentIntent(openPending)
            .setOngoing(true)
            .addAction(android.R.drawable.ic_media_pause, "Stop", stopPending)
            .build()
    }

    override fun onDestroy() {
        if (isRecording.get()) {
            stopSession()
        }
        instance = null
        super.onDestroy()
    }
}
