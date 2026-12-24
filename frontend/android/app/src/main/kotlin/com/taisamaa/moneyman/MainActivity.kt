package com.taisamaa.moneyman

import android.content.Intent
import android.net.Uri
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

// local_auth requires a FragmentActivity host (not the default FlutterActivity)
// so the biometric prompt can attach.
class MainActivity : FlutterFragmentActivity() {
    // The in-app updater (lib/services/app_updater.dart): the app downloads the new APK into its own cache and asks Android's package
    // installer to install it over this app. Android always shows its own "Install update?" confirmation; app data (sign-in, PIN)
    // is kept because the new APK has the same package name and signing key.
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "moneyman/installer").setMethodCallHandler { call, result ->
            when (call.method) {
                "updatesDir" -> {
                    val dir = File(cacheDir, "updates")
                    dir.mkdirs()
                    result.success(dir.absolutePath)
                }
                "canInstall" -> result.success(Build.VERSION.SDK_INT < Build.VERSION_CODES.O || packageManager.canRequestPackageInstalls())
                "openInstallSettings" -> {
                    startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                    result.success(null)
                }
                // Would Android accept this APK as an update of THIS app? "ok", "other_package" (e.g. the prod APK on the dev app: it would
                // install beside it) or "other_signature" (signed with a different key: Android refuses), else "unreadable".
                "checkApk" -> {
                    val path = call.argument<String>("path")
                    result.success(if (path == null) "unreadable" else checkApk(path))
                }
                "install" -> {
                    val path = call.argument<String>("path")
                    val file = path?.let { File(it) }
                    if (file == null || !file.isFile || file.parentFile?.canonicalPath != File(cacheDir, "updates").canonicalPath) {
                        result.error("bad_path", "That file is not a downloaded update.", null)
                    } else {
                        val uri = FileProvider.getUriForFile(this, "$packageName.updates", file)
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun checkApk(path: String): String {
        return try {
            val pm = packageManager
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
            val archive = pm.getPackageArchiveInfo(path, flags) ?: return "unreadable"
            if (archive.packageName != packageName) return "other_package"
            val installed = pm.getPackageInfo(packageName, flags)
            fun certs(info: android.content.pm.PackageInfo): Set<String> =
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.signingInfo?.apkContentsSigners else info.signatures)
                    ?.map { it.toCharsString() }?.toSet() ?: emptySet()
            val a = certs(archive)
            if (a.isEmpty() || a != certs(installed)) "other_signature" else "ok"
        } catch (e: Exception) {
            "unreadable"
        }
    }
}
