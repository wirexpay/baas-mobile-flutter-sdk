package com.wirexapp.baas.example

import android.content.Intent
import android.os.Build
import android.os.Process
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // The Config screen's diagnostic log: the system share sheet, this process's own logcat (where
        // the native SDK writes its diagnostics) and the app's identity for the log header.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "wirex.example/diagnostics")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "share" -> {
                        val text = call.argument<String>("text") ?: ""
                        DiagLogFile.share(this, text, "android-flutter")
                        result.success(null)
                    }
                    "nativeLog" -> result.success(ownLogcat())
                    "appInfo" -> {
                        val info = packageManager.getPackageInfo(packageName, 0)
                        @Suppress("DEPRECATION")
                        val build = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode else info.versionCode.toLong()
                        result.success(
                            mapOf(
                                "appId" to packageName,
                                "version" to (info.versionName ?: "?"),
                                "build" to build.toString(),
                                "model" to "${Build.MANUFACTURER} ${Build.MODEL}",
                                "os" to "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})",
                            ),
                        )
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /** This process's own logcat lines (an app may read its own without `READ_LOGS`), newest last. */
    private fun ownLogcat(): String = try {
        val process = ProcessBuilder("logcat", "-d", "-v", "time", "--pid=${Process.myPid()}", "-t", "4000")
            .redirectErrorStream(true)
            .start()
        val lines = process.inputStream.bufferedReader().use { it.readLines() }
        // The SDK's own tags (`Wirex…`), plus every error and crash; the system's chatter is left out.
        val kept = lines.filter { line ->
            val level = Regex("""\s([VDIWEF])/""").find(line)?.groupValues?.get(1)
            line.contains("/Wirex", ignoreCase = true) || level == "E" || level == "F"
        }
        "(${kept.size} SDK / error lines of ${lines.size})\n" + kept.joinToString("\n")
    } catch (e: Exception) {
        "logcat unavailable: ${e.javaClass.simpleName}: ${e.message}"
    }
}

/** The log as a `.txt` file in the cache, handed to the share sheet through the app's FileProvider. A long text
 *  as EXTRA_TEXT breaks the share (the binder limit is about 1 MB), and a log can be large. */
object DiagLogFile {
    fun share(context: android.content.Context, text: String, stack: String) {
        val dir = java.io.File(context.cacheDir, "diag").apply { mkdirs() }
        val stamp = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH-mm-ss", java.util.Locale.US).format(java.util.Date())
        val file = java.io.File(dir, "wirex-$stack-log-$stamp.txt").apply { writeText(text) }
        val uri = androidx.core.content.FileProvider.getUriForFile(context, "${context.packageName}.diaglog", file)
        val send = android.content.Intent(android.content.Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(android.content.Intent.EXTRA_SUBJECT, "Wirex SDK example — diagnostic log")
            putExtra(android.content.Intent.EXTRA_STREAM, uri)
            clipData = android.content.ClipData.newRawUri(file.name, uri)
            addFlags(android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        val chooser = android.content.Intent.createChooser(send, "Share diagnostic log")
        if (context !is android.app.Activity) chooser.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(chooser)
    }
}
