package com.beatrecorder.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import com.google.android.gms.location.ActivityRecognitionResult
import com.google.android.gms.location.DetectedActivity

class ActivityRecognitionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (ActivityRecognitionResult.hasResult(intent)) {
            val result = ActivityRecognitionResult.extractResult(intent) ?: return
            val elapsedNs = SystemClock.elapsedRealtimeNanos()
            val confidences = IntArray(8) { 0 }
            for (activity in result.probableActivities) {
                when (activity.type) {
                    DetectedActivity.STILL -> confidences[0] = activity.confidence
                    DetectedActivity.ON_FOOT -> confidences[1] = activity.confidence
                    DetectedActivity.WALKING -> confidences[2] = activity.confidence
                    DetectedActivity.RUNNING -> confidences[3] = activity.confidence
                    DetectedActivity.ON_BICYCLE -> confidences[4] = activity.confidence
                    DetectedActivity.IN_VEHICLE -> confidences[5] = activity.confidence
                    DetectedActivity.TILTING -> confidences[6] = activity.confidence
                    DetectedActivity.UNKNOWN -> confidences[7] = activity.confidence
                }
            }
            RecorderService.onActivityRecognitionUpdate(elapsedNs, confidences)
        }
    }
}
