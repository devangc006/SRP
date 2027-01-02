package com.example.mobile_app.har

import java.io.BufferedInputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

class HarTree(
    val feature: ShortArray,
    val threshold: DoubleArray,
    val left: IntArray,
    val right: IntArray,
    val leafProba: DoubleArray,
)

class HarModel(
    val fs: Int,
    val nFeatures: Int,
    val nClasses: Int,
    val smoothK: Int,
    val classes: Array<String>,
    val trees: Array<HarTree>,
) {
    fun predictProba(features: FloatArray): DoubleArray {
        require(features.size == nFeatures) {
            "Expected $nFeatures features, got ${features.size}"
        }
        val acc = DoubleArray(nClasses)
        for (tree in trees) {
            val feat = tree.feature
            val thr = tree.threshold
            val left = tree.left
            val right = tree.right
            var node = 0
            while (true) {
                val fIdx = feat[node].toInt()
                if (fIdx < 0) break
                node = if (features[fIdx].toDouble() <= thr[node]) left[node] else right[node]
            }
            val base = left[node] * nClasses
            val lp = tree.leafProba
            for (c in 0 until nClasses) {
                acc[c] += lp[base + c]
            }
        }
        val invN = 1.0 / trees.size.toDouble()
        for (c in 0 until nClasses) {
            acc[c] *= invN
        }
        return acc
    }

    companion object {
        const val ASSET_NAME = "har_v3_rf.bin"

        fun load(input: InputStream): HarModel {
            val data = BufferedInputStream(input, 1 shl 16).use { it.readBytes() }
            val buf = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN)

            val magic = ByteArray(8)
            buf.get(magic)
            val magicStr = String(magic, Charsets.US_ASCII)
            require(magicStr == "HARRF002") { "Invalid HAR v3 model header: $magicStr" }

            val fs = buf.int
            buf.int // win (unused at runtime)
            buf.int // stride (unused at runtime)
            val nFeatures = buf.int
            val nClasses = buf.int
            val smoothK = buf.int

            val classes = Array(nClasses) { readUtf8(buf) }
            repeat(nFeatures) { skipUtf8(buf) } // featureNames (unused at runtime)

            val nTrees = buf.int
            val trees = Array(nTrees) {
                val nNodes = buf.int
                val nLeaves = buf.int
                val feat = ShortArray(nNodes) { buf.short }
                val thr = DoubleArray(nNodes) { buf.double }
                val left = IntArray(nNodes) { buf.int }
                val right = IntArray(nNodes) { buf.int }
                val leafProba = DoubleArray(nLeaves * nClasses) { buf.double }
                HarTree(feat, thr, left, right, leafProba)
            }

            return HarModel(
                fs = fs,
                nFeatures = nFeatures,
                nClasses = nClasses,
                smoothK = smoothK,
                classes = classes,
                trees = trees,
            )
        }

        private fun readUtf8(buf: ByteBuffer): String {
            val len = buf.int
            val bytes = ByteArray(len)
            buf.get(bytes)
            return String(bytes, Charsets.UTF_8)
        }

        private fun skipUtf8(buf: ByteBuffer) {
            val len = buf.int
            buf.position(buf.position() + len)
        }
    }
}
