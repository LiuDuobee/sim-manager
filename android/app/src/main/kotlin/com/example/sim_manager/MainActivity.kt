package com.example.sim_manager

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var widgetChannel: MethodChannel? = null
    private var pendingWidgetCardId: String? = null

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        extractWidgetCardId(intent)?.let { pendingWidgetCardId = it }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val cardId = extractWidgetCardId(intent) ?: return
        val ch = widgetChannel
        if (ch != null) {
            ch.invokeMethod("openCard", cardId)
        } else {
            pendingWidgetCardId = cardId
        }
    }

    private fun extractWidgetCardId(intent: Intent?): String? {
        if (intent == null) return null
        val fromExtra = intent.getStringExtra(SimVaultWidgetProvider.EXTRA_CARD_ID)
        if (!fromExtra.isNullOrBlank()) return fromExtra
        val data = intent.data
        if (data?.scheme == "simvault" && data.host == "card") {
            return data.lastPathSegment?.takeIf { it.isNotBlank() }
        }
        return null
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "simvault/update")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "abis" -> result.success(Build.SUPPORTED_ABIS.toList())
                    "cacheDir" -> result.success(cacheDir.absolutePath)
                    "install" -> result.success(install(call.argument<String>("path")))
                    "openUrl" -> result.success(openUrl(call.argument<String>("url")))
                    else -> result.notImplemented()
                }
            }
        widgetChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "simvault/widget"
        ).also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "updateSnapshot" -> {
                        val json = call.argument<String>("json") ?: "{}"
                        SimVaultWidgetProvider.saveAndRefresh(applicationContext, json)
                        result.success(null)
                    }
                    "initialCardId" -> {
                        val id = pendingWidgetCardId
                        pendingWidgetCardId = null
                        result.success(id)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    /** "started", "needsPermission" (system settings opened) or "failed". */
    private fun install(path: String?): String {
        if (path == null) return "failed"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()
        ) {
            return try {
                startActivity(
                    Intent(
                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:$packageName")
                    )
                )
                "needsPermission"
            } catch (e: ActivityNotFoundException) {
                "failed"
            }
        }
        return try {
            val uri = FileProvider.getUriForFile(
                this, "$packageName.updates", File(path)
            )
            startActivity(
                Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, "application/vnd.android.package-archive")
                    .addFlags(
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_ACTIVITY_NEW_TASK
                    )
            )
            "started"
        } catch (e: Exception) {
            "failed"
        }
    }

    private fun openUrl(url: String?): Boolean {
        if (url == null) return false
        return try {
            startActivity(
                Intent(Intent.ACTION_VIEW, Uri.parse(url))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
            true
        } catch (e: ActivityNotFoundException) {
            false
        }
    }
}
