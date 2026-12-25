package com.beatrecorder.app

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.LocationManager
import android.media.AudioManager
import android.media.ToneGenerator
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import androidx.core.content.ContextCompat
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import kotlin.math.sqrt

class MainActivity : FlutterActivity() {
    companion object {
        private const val COMMAND_CHANNEL = "com.beatrecorder.app/commands"
        private const val STATUS_CHANNEL = "com.beatrecorder.app/status"
        private const val LIVE_HAR_CHANNEL = "com.beatrecorder.app/live_har"
    }

    private var eventSink: EventChannel.EventSink? = null
    private var liveHarEventSink: EventChannel.EventSink? = null
    private var liveHarSession: LiveHarSession? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, COMMAND_CHANNEL)
            .setMethodCallHandler { call, result ->
                handleCommand(call, result)
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, STATUS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    RecorderService.statusListener = { status ->
                        mainHandler.post {
                            eventSink?.success(status)
                        }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    RecorderService.statusListener = null
                    eventSink = null
                }
            })

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, LIVE_HAR_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    liveHarEventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    liveHarEventSink = null
                }
            })
    }

    override fun onDestroy() {
        liveHarSession?.stop()
        liveHarSession = null
        super.onDestroy()
    }

    private fun handleCommand(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "checkEnvironment" -> {
                result.success(checkEnvironment())
            }
            "getRecordingsBasePath" -> {
                val base = File(getExternalFilesDir(null), "Recordings")
                if (!base.exists()) base.mkdirs()
                result.success(base.absolutePath)
            }
            "startRecording" -> {
                val sessionDir = call.argument<String>("sessionDir")
                val metaJson = call.argument<String>("metaJson")
                val apiEnabled = call.argument<Boolean>("apiEnabled") ?: false
                val liveHarEnabled = call.argument<Boolean>("liveHarEnabled") ?: true

                if (sessionDir == null) {
                    result.error("INVALID_ARGS", "sessionDir is required", null)
                    return
                }

                val sm = getSystemService(Context.SENSOR_SERVICE) as SensorManager
                if (sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) == null ||
                    sm.getDefaultSensor(Sensor.TYPE_GYROSCOPE) == null
                ) {
                    result.error(
                        "MISSING_SENSORS",
                        "Accelerometer and gyroscope are required to record.",
                        null
                    )
                    return
                }

                val dir = File(sessionDir)
                val rawDir = File(dir, "raw").apply { mkdirs() }
                if (metaJson != null) {
                    File(rawDir, "meta.json").writeText(metaJson)
                }

                val intent = Intent(this, RecorderService::class.java).apply {
                    action = RecorderService.ACTION_START
                    putExtra(RecorderService.EXTRA_SESSION_DIR, sessionDir)
                    putExtra(RecorderService.EXTRA_API_ENABLED, apiEnabled)
                    putExtra(RecorderService.EXTRA_LIVE_HAR_ENABLED, liveHarEnabled)
                }
                ContextCompat.startForegroundService(this, intent)
                result.success(true)
            }
            "stopRecording" -> {
                RecorderService.instance?.stopSession()
                result.success(true)
            }
            "logLabelEvent" -> {
                val event = call.argument<String>("event") ?: "label"
                val coarse = call.argument<Int>("coarse") ?: 0
                val fine = call.argument<Int>("fine") ?: 0
                val traffic = call.argument<Int>("traffic") ?: 0
                val road = call.argument<Int>("road") ?: 1
                val condition = call.argument<String>("condition") ?: ""
                val note = call.argument<String>("note") ?: ""
                RecorderService.instance?.logLabelEvent(
                    event, coarse, fine, traffic, road, condition, note
                )
                result.success(true)
            }
            "getActiveSessionState" -> {
                val svc = RecorderService.instance
                if (svc != null && RecorderService.isServiceRunning()) {
                    result.success(svc.getCurrentState())
                } else {
                    result.success(mapOf("isRecording" to false))
                }
            }
            "runRestCalibration" -> {
                val durationSec = call.argument<Int>("durationSeconds") ?: 20
                runRestCalibration(durationSec, result)
            }
            "vibrateCue" -> {
                val cueType = call.argument<String>("type") ?: "default"
                vibrateCue(cueType)
                result.success(true)
            }
            "requestIgnoreBatteryOptimization" -> {
                try {
                    val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                        data = Uri.parse("package:$packageName")
                    }
                    startActivity(intent)
                    result.success(true)
                } catch (_: Exception) {
                    openBatterySettings()
                    result.success(false)
                }
            }
            "openBatterySettings" -> {
                openBatterySettings()
                result.success(true)
            }
            "openLocationSettings" -> {
                startActivity(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS))
                result.success(true)
            }
            "startLivePrediction" -> {
                liveHarSession?.stop()
                val session = LiveHarSession(this) { payload ->
                    liveHarEventSink?.success(payload)
                }
                liveHarSession = session
                val started = session.start()
                result.success(started)
            }
            "stopLivePrediction" -> {
                liveHarSession?.stop()
                liveHarSession = null
                result.success(true)
            }
            "openAppSettings" -> {
                val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.parse("package:$packageName")
                }
                startActivity(intent)
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun openBatterySettings() {
        try {
            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
        } catch (_: Exception) {
            startActivity(Intent(Settings.ACTION_SETTINGS))
        }
    }

    private fun checkEnvironment(): Map<String, Any?> {
        val sm = getSystemService(Context.SENSOR_SERVICE) as SensorManager
        val hasAccel = sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) != null
        val hasGyro = sm.getDefaultSensor(Sensor.TYPE_GYROSCOPE) != null

        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        val batteryExempt = pm.isIgnoringBatteryOptimizations(packageName)

        val lm = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        val gpsEnabled = lm.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
            lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)

        val playServicesAvailable = GoogleApiAvailability.getInstance()
            .isGooglePlayServicesAvailable(this) == ConnectionResult.SUCCESS

        val baseDir = getExternalFilesDir(null) ?: filesDir
        val stat = StatFs(baseDir.absolutePath)
        val freeBytes = stat.availableBytes

        val batIntent = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = batIntent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = batIntent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
        val batteryPercent = if (level >= 0 && scale > 0) (level * 100) / scale else -1

        return mapOf(
            "hasAccel" to hasAccel,
            "hasGyro" to hasGyro,
            "batteryExempt" to batteryExempt,
            "gpsEnabled" to gpsEnabled,
            "playServicesAvailable" to playServicesAvailable,
            "freeStorageBytes" to freeBytes,
            "batteryPercent" to batteryPercent,
            "manufacturer" to Build.MANUFACTURER,
            "model" to Build.MODEL,
            "sdkInt" to Build.VERSION.SDK_INT
        )
    }

    private fun vibrateCue(type: String = "default") {
        val vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val vm = getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager
            vm.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val effect = when (type) {
                "target_reached" -> VibrationEffect.createWaveform(
                    longArrayOf(0, 180, 120, 180, 120, 320), -1
                )
                "warning" -> VibrationEffect.createWaveform(
                    longArrayOf(0, 120, 80, 120), -1
                )
                else -> VibrationEffect.createOneShot(250L, VibrationEffect.DEFAULT_AMPLITUDE)
            }
            vibrator.vibrate(effect)
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(250L)
        }

        try {
            val tone = when (type) {
                "target_reached" -> ToneGenerator.TONE_PROP_ACK
                "countdown_end" -> ToneGenerator.TONE_PROP_BEEP
                "warning" -> ToneGenerator.TONE_PROP_BEEP2
                else -> -1
            }
            if (tone >= 0) {
                val tg = ToneGenerator(AudioManager.STREAM_NOTIFICATION, 75)
                tg.startTone(tone, 220)
                mainHandler.postDelayed({ tg.release() }, 400L)
            }
        } catch (_: Exception) {}
    }

    private fun runRestCalibration(durationSeconds: Int, result: MethodChannel.Result) {
        val sm = getSystemService(Context.SENSOR_SERVICE) as SensorManager
        val accel = sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
        val gyro = sm.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
        if (accel == null || gyro == null) {
            result.error("MISSING_SENSORS", "Accelerometer and gyroscope required", null)
            return
        }

        val accelSamples = ArrayList<FloatArray>(durationSeconds * 110)
        val gyroSamples = ArrayList<FloatArray>(durationSeconds * 110)

        val listener = object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) {
                when (event.sensor.type) {
                    Sensor.TYPE_ACCELEROMETER -> {
                        synchronized(accelSamples) {
                            accelSamples.add(floatArrayOf(event.values[0], event.values[1], event.values[2]))
                        }
                    }
                    Sensor.TYPE_GYROSCOPE -> {
                        synchronized(gyroSamples) {
                            gyroSamples.add(floatArrayOf(event.values[0], event.values[1], event.values[2]))
                        }
                    }
                }
            }
            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        }

        sm.registerListener(listener, accel, 10_000, 0)
        sm.registerListener(listener, gyro, 10_000, 0)

        mainHandler.postDelayed({
            sm.unregisterListener(listener)
            val (aMean, aStd) = computeMeanStd(accelSamples)
            val (gMean, gStd) = computeMeanStd(gyroSamples)
            result.success(
                mapOf(
                    "durationSec" to durationSeconds,
                    "sampleCountAccel" to accelSamples.size,
                    "sampleCountGyro" to gyroSamples.size,
                    "accelMean" to aMean,
                    "accelStd" to aStd,
                    "gyroMean" to gMean,
                    "gyroStd" to gStd
                )
            )
        }, durationSeconds * 1000L)
    }

    private fun computeMeanStd(samples: List<FloatArray>): Pair<List<Double>, List<Double>> {
        if (samples.isEmpty()) {
            return Pair(listOf(0.0, 0.0, 0.0), listOf(0.0, 0.0, 0.0))
        }
        val n = samples.size.toDouble()
        val sum = DoubleArray(3)
        for (s in samples) {
            sum[0] += s[0]
            sum[1] += s[1]
            sum[2] += s[2]
        }
        val mean = listOf(sum[0] / n, sum[1] / n, sum[2] / n)
        val sq = DoubleArray(3)
        for (s in samples) {
            for (i in 0..2) {
                val d = s[i] - mean[i]
                sq[i] += d * d
            }
        }
        val denom = if (samples.size > 1) (samples.size - 1).toDouble() else 1.0
        val std = listOf(sqrt(sq[0] / denom), sqrt(sq[1] / denom), sqrt(sq[2] / denom))
        return Pair(mean, std)
    }
}
