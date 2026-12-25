package com.beatrecorder.app

import android.content.Context

object HarModelCache {
    @Volatile
    private var cached: HarModel? = null
    private val lock = Any()

    fun getOrNull(): HarModel? = cached

    fun getOrLoad(context: Context): HarModel {
        cached?.let { return it }
        synchronized(lock) {
            cached?.let { return it }
            val loaded = context.assets.open(HarModel.ASSET_NAME).use { HarModel.load(it) }
            cached = loaded
            return loaded
        }
    }
}
