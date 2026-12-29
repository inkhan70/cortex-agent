package com.clusterlab.cortex_ai_agent

import android.os.StatFs
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val storageChannelName = "com.clusterlab.cortex_ai_agent/storage"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            storageChannelName
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getStorageInfo" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrBlank()) {
                        result.error("INVALID_PATH", "A storage path is required.", null)
                        return@setMethodCallHandler
                    }

                    try {
                        val target = File(path)
                        if (!target.exists() && !target.mkdirs()) {
                            result.error(
                                "PATH_UNAVAILABLE",
                                "The model storage directory is unavailable.",
                                null
                            )
                            return@setMethodCallHandler
                        }
                        val stat = StatFs(target.absolutePath)
                        result.success(
                            mapOf(
                                "availableBytes" to stat.availableBytes,
                                "totalBytes" to stat.totalBytes
                            )
                        )
                    } catch (exception: Exception) {
                        result.error(
                            "STORAGE_QUERY_FAILED",
                            exception.message ?: "Could not query storage.",
                            null
                        )
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
