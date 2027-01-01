package com.dwprod.godutch

import android.app.ActivityManager
import android.content.ActivityNotFoundException
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.view.textclassifier.TextClassifier
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var receiptScan: ReceiptScanChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = ReceiptScanChannel(this)
        receiptScan = channel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ReceiptScanChannel.NAME)
            .setMethodCallHandler(channel)
        // The commit this build is from (#176), set by build.gradle.kts.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.dwprod.godutch/build_info")
            .setMethodCallHandler { call, result ->
                if (call.method == "gitCommit") result.success(BuildConfig.GIT_COMMIT) else result.notImplemented()
            }
        // The Join screen's paste suggestion (#221): whether the clipboard
        // probably holds a link, from its description, without reading it.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.dwprod.godutch/paste_link")
            .setMethodCallHandler { call, result ->
                if (call.method == "probablyHasLink") result.success(clipboardProbablyHasLink())
                else result.notImplemented()
            }
        // Whether the notification check may run with the app closed, for
        // lib/services/notifications/background_access.dart.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.dwprod.godutch/background")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "access" -> result.success(backgroundAccess())
                    "openSettings" -> {
                        try {
                            startActivity(
                                Intent(
                                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                    Uri.fromParts("package", packageName, null),
                                )
                            )
                            result.success(null)
                        } catch (e: ActivityNotFoundException) {
                            result.error("unavailable", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun backgroundAccess(): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            getSystemService(ActivityManager::class.java)?.isBackgroundRestricted == true
        ) {
            return "restricted"
        }
        val exempt =
            getSystemService(PowerManager::class.java)?.isIgnoringBatteryOptimizations(packageName) == true
        return if (exempt) "unrestricted" else "optimized"
    }

    private fun clipboardProbablyHasLink(): Boolean {
        val clip = getSystemService(ClipboardManager::class.java)?.primaryClipDescription ?: return false
        if (clip.hasMimeType(ClipDescription.MIMETYPE_TEXT_URILIST)) return true
        if (!clip.hasMimeType("text/*")) return false
        // Android 12 classifies copied text; before it, any text may be one.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            clip.classificationStatus == ClipDescription.CLASSIFICATION_COMPLETE
        ) {
            return clip.getConfidenceScore(TextClassifier.TYPE_URL) > 0.5f
        }
        return true
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (receiptScan?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }
}
