package com.nox.nox_iptv

import android.app.KeyguardManager
import android.os.PowerManager
import android.content.BroadcastReceiver
import android.content.IntentFilter
import androidx.core.content.ContextCompat
import android.app.PictureInPictureParams
import android.app.PictureInPictureUiState
import android.graphics.Rect
import android.util.Rational
import android.app.ActivityManager
import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.content.Intent
import android.os.Build
import android.view.KeyEvent
import android.net.Uri
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.Manifest
import android.content.ContentValues
import android.media.MediaScannerConnection
import android.os.Environment
import android.provider.MediaStore

/**
 * Exposes ActivityManager's real device memory info to Dart — Flutter has
 * no built-in way to ask "how much RAM does this specific device have",
 * and the app's image cache ceiling needs that to scale itself per device
 * instead of using one fixed number for every Firestick regardless of how
 * much headroom it actually has (see main.dart's _configureImageCache).
 * Mirrors how Glide, the standard Android image-loading library, sizes
 * its own cache via ActivityManager.isLowRamDevice()/getMemoryInfo().
 *
 */
class MainActivity : FlutterActivity() {
    private val immersiveBars by lazy { ImmersiveSystemBars(window) }
    private var systemUiChannel: MethodChannel? = null

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        immersiveBars.onWindowFocusChanged(hasFocus)
    }

    private var remoteChannel: MethodChannel? = null
    private val remoteBack = TvBackGesture(
        shortPress = { normalRemoteBack() },
        longPress = {
            remoteChannel?.invokeMethod("fullscreen", null, object : MethodChannel.Result {
                override fun success(result: Any?) { if (result != true) normalRemoteBack() }
                override fun error(code: String, message: String?, details: Any?) { normalRemoteBack() }
                override fun notImplemented() { normalRemoteBack() }
            })
        })

    @Suppress("DEPRECATION")
    private fun normalRemoteBack() { if (!activityStopped) super.onBackPressed() }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.keyCode == KeyEvent.KEYCODE_BACK) {
            val consumed = when (event.action) {
                KeyEvent.ACTION_DOWN -> remoteBack.down(event.repeatCount, event.eventTime - event.downTime)
                KeyEvent.ACTION_UP -> remoteBack.up(event.isCanceled)
                else -> false
            }
            if (consumed) return true
        } else if (event.action == KeyEvent.ACTION_DOWN) {
            remoteBack.cancel()
        }
        return super.dispatchKeyEvent(event)
    }
    /**
     * Android TV starts with a transparent Flutter window so Multiview's native tile
     * SurfaceViews behind Flutter show through the holes the tiles draw. Phones and
     * tablets keep the opaque window and the texture path. Keep this answer in step with
     * NativeMultiviewTiles.enabled in Dart (DeviceTypeService.isTelevision).
     */
    override fun getBackgroundMode(): BackgroundMode =
        if (isTelevisionDevice()) BackgroundMode.transparent else super.getBackgroundMode()

    /** TV UI mode, or the leanback / television feature (Fire TV reports its UI mode unevenly). */
    private fun isTelevisionDevice(): Boolean {
        val uiModeManager = getSystemService(Context.UI_MODE_SERVICE) as UiModeManager
        val isTvUiMode = uiModeManager.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION
        val hasLeanback =
            packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
                packageManager.hasSystemFeature(PackageManager.FEATURE_TELEVISION)
        return isTvUiMode || hasLeanback
    }

    private val MEMORY_CHANNEL = "com.nox.nox_iptv/device_memory"
    private val DEVICE_CHANNEL = "com.nox.nox_iptv/device_type"
    private val MEDIA_CHANNEL = "com.nox.nox_iptv/media_library"
    private val ARTWORK_PERMISSION = 4701
    private var pendingArtwork: ByteArray? = null
    private var pendingArtworkName: String? = null
    private var pendingArtworkType: String? = null
    private var pendingArtworkResult: MethodChannel.Result? = null

    private var pipChannel: MethodChannel? = null
    private var pipEnabled = false
    private var pipAutoEnter = false
    private var pipRatio = 16.0 / 9.0
    private var activityStopped = false
    private var wasPipSinceResume = false
    private var mediaSessionEnabled = false
    private var mediaPlaying = false
    private var playbackServiceStarted = false
    private var screenOffPlayback = false

    private fun isScreenLocked(): Boolean =
        !getSystemService(PowerManager::class.java).isInteractive ||
            getSystemService(KeyguardManager::class.java).isKeyguardLocked

    private fun reportBackground(resume: Boolean, dismissed: Boolean = false) {
        screenOffPlayback = mediaSessionEnabled && isScreenLocked()
        pipChannel?.invokeMethod("background", mapOf(
            "resume" to resume, "screenOff" to screenOffPlayback,
            "dismissed" to (dismissed && !screenOffPlayback)))
    }

    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_SCREEN_OFF -> {
                    if (mediaSessionEnabled && mediaPlaying) {
                        screenOffPlayback = true
                        pipChannel?.invokeMethod("background", mapOf(
                            "resume" to false, "screenOff" to true))
                    }
                }
                Intent.ACTION_USER_PRESENT -> {
                    val pip = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && isInPictureInPictureMode
                    if (screenOffPlayback) {
                        if (activityStopped && !pip) reportBackground(false)
                        else {
                            screenOffPlayback = false
                            pipChannel?.invokeMethod("foreground", null)
                        }
                    }
                }
            }
        }
    }

    private fun shutdownPlaybackService() {
        if (!playbackServiceStarted) return
        playbackServiceStarted = false
        try {
            // Keep stop ordered behind a pending start during channel changes.
            startService(Intent(this, PlaybackForegroundService::class.java)
                .setAction(PlaybackForegroundService.SHUTDOWN))
        } catch (_: IllegalStateException) {
            // The OS may already have stopped the service while backgrounded.
            stopService(Intent(this, PlaybackForegroundService::class.java))
        }
    }

    private fun updatePlaybackService(title: String) {
        if (!mediaSessionEnabled) {
            shutdownPlaybackService()
            return
        }
        if (!playbackServiceStarted && activityStopped) return
        val intent = Intent(this, PlaybackForegroundService::class.java)
            .putExtra("title", title).putExtra("playing", mediaPlaying)
        try {
            // We start only from a visible activity (or update an existing
            // foreground service). onCreate promotes immediately. A normal
            // start avoids a foreground-start deadline expiring while the TV's
            // main thread is busy creating its native video decoder/view.
            startService(intent)
            playbackServiceStarted = true
        } catch (_: IllegalStateException) {
            playbackServiceStarted = false
        } catch (_: SecurityException) {
            playbackServiceStarted = false
        }
    }


    private fun supportsPip(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun pipParams(): PictureInPictureParams {
        val ratio = pipRatio.coerceIn(0.42, 2.39)
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(Rational((ratio * 10000).toInt(), 10000))
        // Crop the transition to the video, excluding portrait letterboxing.
        val bounds = Rect()
        window.decorView.getGlobalVisibleRect(bounds)
        if (!bounds.isEmpty) {
            val width = minOf(bounds.width(), (bounds.height() * ratio).toInt())
            val height = minOf(bounds.height(), (bounds.width() / ratio).toInt())
            val left = bounds.centerX() - width / 2
            val top = bounds.centerY() - height / 2
            builder.setSourceRectHint(Rect(left, top, left + width, top + height))
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // Home opens PiP only when Settings > General opted in; the
            // mini-player button enters explicitly, which does not use this.
            builder.setAutoEnterEnabled(pipEnabled && pipAutoEnter)
            builder.setSeamlessResizeEnabled(true)
        }
        return builder.build()
    }

    private fun updatePipParams() {
        if (!supportsPip()) return
        try {
            setPictureInPictureParams(pipParams())
        } catch (_: IllegalArgumentException) {
            // OEM implementations can impose stricter aspect-ratio limits.
        } catch (_: IllegalStateException) {
            // Activity is already leaving.
        }
    }

    private fun enterPip(): Boolean {
        if (!supportsPip() || !pipEnabled || activityStopped) return false
        return try {
            enterPictureInPictureMode(pipParams())
        } catch (_: IllegalStateException) {
            false
        } catch (_: IllegalArgumentException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S && pipAutoEnter) enterPip()
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        if (isInPictureInPictureMode) wasPipSinceResume = true
        pipChannel?.invokeMethod("modeChanged", isInPictureInPictureMode)
        // Closing PiP can deliver its mode callback after onStop.
        if (!isInPictureInPictureMode && activityStopped) {
            reportBackground(false, dismissed = true)
        }
    }

    override fun onPictureInPictureUiStateChanged(pipState: PictureInPictureUiState) {
        super.onPictureInPictureUiStateChanged(pipState)
        if (Build.VERSION.SDK_INT >= 35 && pipState.isTransitioningToPip) {
            pipChannel?.invokeMethod("modeChanged", true)
        }
    }

    override fun onStart() {
        super.onStart()
        activityStopped = false
        screenOffPlayback = false
        pipChannel?.invokeMethod("foreground", null)
    }

    override fun onResume() {
        super.onResume()
        wasPipSinceResume = false
    }

    override fun onStop() {
        remoteBack.cancel()
        activityStopped = true
        val wasPip = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && isInPictureInPictureMode
        // Visible PiP stays STARTED. STOPPED means hidden/dismissed.
        reportBackground(!(wasPip || wasPipSinceResume), dismissed = wasPip || wasPipSinceResume)
        super.onStop()
    }

    override fun onDestroy() {
        systemUiChannel?.setMethodCallHandler(null)
        immersiveBars.setImmersive(false)
        remoteBack.enabled = false
        remoteChannel?.setMethodCallHandler(null)
        unregisterReceiver(screenReceiver)
        PlaybackForegroundService.onAction = null
        shutdownPlaybackService()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Launchers such as Projectivy take a picture per app, and they can
        // only pick files the device itself can see. The artwork ships in the
        // app's assets, so the app writes it into Pictures on request instead
        // of leaving the viewer to copy files onto the television by hand.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MEDIA_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method != "saveImage") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val bytes = call.argument<ByteArray>("bytes")
            val name = call.argument<String>("name")
            val mime = call.argument<String>("mime") ?: "image/png"
            if (bytes == null || name == null) {
                result.error("bad_arguments", "Image data and a file name are required", null)
                return@setMethodCallHandler
            }
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q &&
                ContextCompat.checkSelfPermission(
                    this, Manifest.permission.WRITE_EXTERNAL_STORAGE
                ) != PackageManager.PERMISSION_GRANTED
            ) {
                pendingArtwork = bytes
                pendingArtworkName = name
                pendingArtworkType = mime
                pendingArtworkResult = result
                requestPermissions(
                    arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), ARTWORK_PERMISSION)
                return@setMethodCallHandler
            }
            result.success(saveArtwork(bytes, name, mime))
        }
        systemUiChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger,
            "com.nox.nox_iptv/system_ui").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "setImmersive" && call.arguments is Boolean) {
                    immersiveBars.setImmersive(call.arguments as Boolean)
                    result.success(null)
                } else result.notImplemented()
            }
        }
        remoteChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger,
            "com.nox.nox_iptv/tv_remote").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "setEnabled") {
                    remoteBack.enabled = call.arguments == true
                    result.success(null)
                } else result.notImplemented()
            }
        }
        ContextCompat.registerReceiver(this, screenReceiver, IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_USER_PRESENT)
        }, ContextCompat.RECEIVER_NOT_EXPORTED)
        PlaybackForegroundService.onAction = { action ->
            pipChannel?.invokeMethod("mediaAction", action)
        }

        pipChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger,
            "com.nox.nox_iptv/picture_in_picture").also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "isSupported" -> result.success(supportsPip())
                    "update" -> {
                        pipEnabled = call.argument<Boolean>("enabled") == true
                        pipAutoEnter = call.argument<Boolean>("autoEnter") == true
                        val ratio = call.argument<Double>("aspectRatio") ?: (16.0 / 9.0)
                        pipRatio = if (ratio.isFinite() && ratio > 0) ratio else 16.0 / 9.0
                        mediaSessionEnabled = call.argument<Boolean>("mediaSession") == true
                        mediaPlaying = call.argument<Boolean>("playing") == true
                        updatePlaybackService(call.argument<String>("title") ?: "StreamSports")
                        updatePipParams()
                        result.success(null)
                    }
                    "enter" -> result.success(enterPip())
                    else -> result.notImplemented()
                }
            }
        }
        window.decorView.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
            if (pipEnabled) updatePipParams()
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MEMORY_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "getMemoryInfo") {
                val activityManager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                val memoryInfo = ActivityManager.MemoryInfo()
                activityManager.getMemoryInfo(memoryInfo)
                result.success(
                    mapOf(
                        "totalMemBytes" to memoryInfo.totalMem,
                        "isLowRamDevice" to activityManager.isLowRamDevice
                    )
                )
            } else {
                result.notImplemented()
            }
        }

        // Is this actually a television? Asked because the previous
        // "auto" layout heuristic compared MediaQuery width against a
        // fixed logical-pixel threshold, and a 1080p TV running at 2x
        // density reports 960dp — under the threshold — so every Android
        // TV box and Fire Stick silently got the phone layout on first
        // launch. Screen size cannot distinguish a TV from a tablet;
        // Android's own UI mode can.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEVICE_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "isTelevision") {
                result.success(isTelevisionDevice())
            } else if (call.method == "deviceName") {
                // The name the other device lists this one as. Android TV keeps
                // a viewer-chosen name; phones and boxes usually only have a
                // model, which still beats a row reading "This device". An
                // "unknown" maker or model is empty, not a name.
                val chosen = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N_MR1) {
                    Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
                } else null
                fun known(value: String) = value.trim().takeUnless {
                    it.isEmpty() || it.equals("unknown", true)
                }.orEmpty()
                val maker = known(Build.MANUFACTURER.orEmpty())
                val model = known(Build.MODEL.orEmpty())
                val fallback = when {
                    model.isEmpty() -> maker
                    maker.isEmpty() || model.contains(maker, true) -> model
                    else -> "$maker $model"
                }.replaceFirstChar { it.uppercase() }
                result.success(chosen?.trim()?.takeIf { it.isNotEmpty() } ?: fallback.takeIf { it.isNotEmpty() })
            } else {
                result.notImplemented()
            }
        }

        // In-app updates: the APK is already downloaded into the cache by
        // AppUpdateService, so this only has to hand it to the system
        // installer. Android refuses that intent until the user has granted
        // "install unknown apps" to this app, which is why the permission
        // state is reported back instead of failing silently.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.nox.nox_iptv/updater").setMethodCallHandler { call, result ->
            when (call.method) {
                "installApk" -> result.success(installApk(call.argument<String>("path")))
                "openInstallSettings" -> {
                    val opened = try {
                        startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                        true
                    } catch (_: Exception) {
                        false
                    }
                    result.success(opened)
                }
                else -> result.notImplemented()
            }
        }

    }

    /** Returns "saved", "permission" or "failed". */
    private fun saveArtwork(bytes: ByteArray, name: String, mime: String): String {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = ContentValues().apply {
                    put(MediaStore.Images.Media.DISPLAY_NAME, name)
                    put(MediaStore.Images.Media.MIME_TYPE, mime)
                    put(
                        MediaStore.Images.Media.RELATIVE_PATH,
                        Environment.DIRECTORY_PICTURES + "/StreamSports"
                    )
                    put(MediaStore.Images.Media.IS_PENDING, 1)
                }
                val uri = contentResolver
                    .insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                    ?: return "failed"
                contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                    ?: return "failed"
                values.clear()
                values.put(MediaStore.Images.Media.IS_PENDING, 0)
                contentResolver.update(uri, values, null, null)
                "saved"
            } else {
                @Suppress("DEPRECATION")
                val folder = File(
                    Environment.getExternalStoragePublicDirectory(
                        Environment.DIRECTORY_PICTURES),
                    "StreamSports"
                )
                if (!folder.exists() && !folder.mkdirs()) return "failed"
                val file = File(folder, name)
                file.writeBytes(bytes)
                MediaScannerConnection.scanFile(
                    this, arrayOf(file.absolutePath), arrayOf(mime), null)
                "saved"
            }
        } catch (_: Exception) {
            "failed"
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != ARTWORK_PERMISSION) return
        val result = pendingArtworkResult ?: return
        val bytes = pendingArtwork
        val name = pendingArtworkName
        val mime = pendingArtworkType ?: "image/png"
        pendingArtworkResult = null
        pendingArtwork = null
        pendingArtworkName = null
        pendingArtworkType = null
        if (grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED &&
            bytes != null && name != null
        ) {
            result.success(saveArtwork(bytes, name, mime))
        } else {
            result.success("permission")
        }
    }

    /** Returns "started", "permission", "missing" or "failed". */
    private fun installApk(path: String?): String {
        if (path == null) return "failed"
        val file = File(path)
        if (!file.exists()) return "missing"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()
        ) return "permission"
        return try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            startActivity(
                Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, "application/vnd.android.package-archive")
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            )
            "started"
        } catch (_: Exception) {
            "failed"
        }
    }
}
