package com.example.mobile_app

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.Signature
import java.security.spec.ECGenParameterSpec

class MainActivity : FlutterFragmentActivity() {
    companion object {
        private const val TEE_CHANNEL = "com.example.mobile_app/tee"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, TEE_CHANNEL)
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "getOrCreatePublicKeyPem" -> {
                            val alias = call.argument<String>("alias")
                                ?: return@setMethodCallHandler result.error(
                                    "INVALID_ARGS",
                                    "alias is required",
                                    null
                                )
                            result.success(getOrCreatePublicKeyPem(alias))
                        }

                        "signNonce" -> {
                            val alias = call.argument<String>("alias")
                            val nonce = call.argument<String>("nonce")
                            if (alias.isNullOrBlank() || nonce.isNullOrBlank()) {
                                return@setMethodCallHandler result.error(
                                    "INVALID_ARGS",
                                    "alias and nonce are required",
                                    null
                                )
                            }
                            result.success(signNonce(alias, nonce))
                        }

                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("TEE_ERROR", e.message ?: "Keystore operation failed", null)
                }
            }
    }

    private fun ensureKeyPair(alias: String): KeyStore {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE)
        ks.load(null)
        if (!ks.containsAlias(alias)) {
            val kpg = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, ANDROID_KEYSTORE)
            val spec = KeyGenParameterSpec.Builder(
                alias,
                KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY
            )
                .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                .setDigests(KeyProperties.DIGEST_SHA256)
                .build()
            kpg.initialize(spec)
            kpg.generateKeyPair()
            ks.load(null)
        }
        return ks
    }

    private fun getOrCreatePublicKeyPem(alias: String): String {
        val ks = ensureKeyPair(alias)
        val cert = ks.getCertificate(alias)
            ?: throw IllegalStateException("Keystore certificate missing for alias $alias")
        val spkiDer = cert.publicKey.encoded
        val b64 = Base64.encodeToString(spkiDer, Base64.NO_WRAP)
        val lines = b64.chunked(64).joinToString("\n")
        return "-----BEGIN PUBLIC KEY-----\n$lines\n-----END PUBLIC KEY-----"
    }

    private fun signNonce(alias: String, nonce: String): String {
        val ks = ensureKeyPair(alias)
        val entry = ks.getEntry(alias, null) as? KeyStore.PrivateKeyEntry
            ?: throw IllegalStateException("Keystore private key missing for alias $alias")
        val sig = Signature.getInstance("SHA256withECDSA")
        sig.initSign(entry.privateKey)
        sig.update(nonce.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(sig.sign(), Base64.NO_WRAP)
    }
}
