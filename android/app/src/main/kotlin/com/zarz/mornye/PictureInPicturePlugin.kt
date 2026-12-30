package com.zarz.mornye

import android.app.Activity
import android.app.PictureInPictureParams
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Rational
import androidx.annotation.RequiresApi
import androidx.core.app.ActivityCompat
import androidx.core.app.OnPictureInPictureModeChangedProvider
import androidx.core.app.PictureInPictureModeChangedInfo
import androidx.core.util.Consumer
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

/**
 * Moves the app into a small window when the person leaves it while Dart wants that. Dart draws
 * the song there. Android puts previous, play and next on the window itself, as the app holds a
 * media session.
 */
class PictureInPicturePlugin :
    FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler, PluginRegistry.UserLeaveHintListener,
    DefaultLifecycleObserver {
    private lateinit var channel: MethodChannel
    private lateinit var context: Context
    private var binding: ActivityPluginBinding? = null
    private var wanted = false

    /** A picker or a permission window comes over the app, which waits under it at its full size. */
    private var waits = false
    private val main = Handler(Looper.getMainLooper())
    private val modeChanged = Consumer<PictureInPictureModeChangedInfo> { tell(it.isInPictureInPictureMode) }

    private val supported: Boolean
        get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            context.packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE) &&
            !context.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "com.zarz.mornye/picture_in_picture")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "supported" -> result.success(supported)
            "want" -> {
                wanted = call.arguments == true
                offer()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun tell(shown: Boolean) = channel.invokeMethod("shown", shown)

    /** From Android 12 on the system moves the app by itself, in one motion with the swipe home. */
    private fun offer() {
        val activity = binding?.activity ?: return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S || !supported) return
        try {
            activity.setPictureInPictureParams(params(wanted && !waits))
        } catch (e: IllegalStateException) {
            android.util.Log.w("Mornye", "No picture in picture: ${e.message}")
        }
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun params(byItself: Boolean): PictureInPictureParams =
        PictureInPictureParams.Builder().setAspectRatio(Rational(2, 3)).apply {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                setAutoEnterEnabled(byItself)
                // The page changes into the song's window, so its picture must not stretch.
                setSeamlessResizeEnabled(false)
            }
        }.build()

    override fun onUserLeaveHint() {
        val activity = binding?.activity ?: return
        if (!wanted || waits || !supported) return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) return
        try {
            activity.enterPictureInPictureMode(params(false))
        } catch (e: IllegalStateException) {
            android.util.Log.w("Mornye", "No picture in picture: ${e.message}")
        }
    }

    /** Called before the app opens a window it waits for. */
    fun waitsForWindow() {
        if (!wanted) return
        waits = true
        offer()
        main.removeCallbacks(noWindow)
        main.postDelayed(noWindow, 1000)
    }

    /** The window did not open: no app for it, or the permission was already there. */
    private val noWindow = Runnable {
        val lifecycle = (binding?.activity as? LifecycleOwner)?.lifecycle ?: return@Runnable
        if (lifecycle.currentState == Lifecycle.State.RESUMED) stopWaiting()
    }

    private fun stopWaiting() {
        if (!waits) return
        waits = false
        offer()
    }

    override fun onResume(owner: LifecycleOwner) = stopWaiting()

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        this.binding = binding
        val activity = binding.activity
        binding.addOnUserLeaveHintListener(this)
        (activity as? OnPictureInPictureModeChangedProvider)?.addOnPictureInPictureModeChangedListener(modeChanged)
        (activity as? LifecycleOwner)?.lifecycle?.addObserver(this)
        ActivityCompat.setPermissionCompatDelegate(PermissionWindows())
        offer()
        tell(Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && activity.isInPictureInPictureMode)
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivityForConfigChanges() {
        val binding = binding ?: return
        val activity = binding.activity
        binding.removeOnUserLeaveHintListener(this)
        (activity as? OnPictureInPictureModeChangedProvider)?.removeOnPictureInPictureModeChangedListener(modeChanged)
        (activity as? LifecycleOwner)?.lifecycle?.removeObserver(this)
        ActivityCompat.setPermissionCompatDelegate(null)
        main.removeCallbacks(noWindow)
        waits = false
        this.binding = null
    }

    override fun onDetachedFromActivity() {
        onDetachedFromActivityForConfigChanges()
        tell(false)
    }

    /** Notes each request for a permission, and leaves it to Android. */
    private inner class PermissionWindows : ActivityCompat.PermissionCompatDelegate {
        override fun requestPermissions(activity: Activity, permissions: Array<String>, requestCode: Int): Boolean {
            waitsForWindow()
            return false
        }

        override fun onActivityResult(activity: Activity, requestCode: Int, resultCode: Int, data: Intent?) = false
    }
}
