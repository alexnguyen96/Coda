package com.zarz.mornye

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * The web views extensions get: a locked one for the page an extension brings along, and one to
 * sign in on a website. Neither shares cookies or storage with anything else.
 */
class ExtensionWebViewsPlugin : FlutterPlugin {
    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        binding.platformViewRegistry.registerViewFactory(VIEW_TYPE, Factory(binding.binaryMessenger))
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) = Unit

    private class Factory(private val messenger: BinaryMessenger) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
        override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
            val channel = MethodChannel(messenger, "$VIEW_TYPE/$viewId")
            val callback = (args as? Map<*, *>)?.get("callback") as? String
            return ExtensionWebView(context, channel, callback)
        }
    }

    companion object {
        const val VIEW_TYPE = "com.zarz.mornye/extension_web"
    }
}

/**
 * With a [callback] it signs in on a website and ends at that address; without one it shows a page
 * Dart gives it, which can go nowhere. What the page may load is up to the policy in its head.
 */
private class ExtensionWebView(
    context: Context,
    private val channel: MethodChannel,
    private val callback: String?,
) : PlatformView, MethodChannel.MethodCallHandler {
    /** Null on a phone without a web view, or while it is being updated. */
    private var web: WebView? = runCatching { WebView(context) }.getOrNull()
    private val view: View = web ?: View(context)

    init {
        if (callback != null) forgetSites()
        web?.let(::prepare)
        channel.setMethodCallHandler(this)
    }

    override fun getView(): View = view

    override fun dispose() {
        channel.setMethodCallHandler(null)
        drop()
        if (callback != null) forgetSites()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val web = web
        if (web == null) {
            result.error("unavailable", "No web view", null)
            return
        }
        when (call.method) {
            "show" -> web.loadDataWithBaseURL(null, call.arguments as String, "text/html", "utf-8", null)
            "open" -> web.loadUrl(call.arguments as String)
            // The argument is JSON, which is a value in the page's language too.
            "tell" -> web.evaluateJavascript("CodaPage.receive(${call.arguments as String})", null)
            else -> {
                result.notImplemented()
                return
            }
        }
        result.success(null)
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun prepare(web: WebView) {
        web.settings.apply {
            javaScriptEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            setGeolocationEnabled(false)
            domStorageEnabled = callback != null
        }
        web.webViewClient = Client()
        if (callback == null) {
            web.setBackgroundColor(Color.TRANSPARENT)
            web.isLongClickable = true
            web.addJavascriptInterface(Host(), "CodaPageHost")
        }
    }

    private fun drop() {
        val web = web ?: return
        this.web = null
        (web.parent as? ViewGroup)?.removeView(web)
        web.destroy()
    }

    private fun forgetSites() {
        // Both throw without a web view on the phone.
        runCatching {
            CookieManager.getInstance().removeAllCookies(null)
            WebStorage.getInstance().deleteAllData()
        }
    }

    private inner class Host {
        /** Runs on a thread of the web view. */
        @JavascriptInterface
        fun post(message: String) {
            view.post { if (web != null) channel.invokeMethod("message", message) }
        }
    }

    private inner class Client : WebViewClient() {
        /** Whether the page may not go to [address]. */
        private fun stops(address: String): Boolean {
            if (callback == null) return true
            if (isCallback(address, callback)) {
                channel.invokeMethod("callback", address)
                return true
            }
            return !address.startsWith("https://", ignoreCase = true)
        }

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
            if (request.isForMainFrame) stops(request.url.toString()) else callback == null

        override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) {
            if (callback == null) return
            // A form that is posted is not asked about before.
            if (stops(url)) view.stopLoading() else channel.invokeMethod("address", url)
        }

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (callback == null || !request.isForMainFrame || isCallback(request.url.toString(), callback)) return
            channel.invokeMethod("failed", error.description.toString())
        }

        /** Without this the whole app ends with the page. */
        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            drop()
            channel.invokeMethod("failed", null)
            return true
        }
    }
}

/** Whether [address] is [callback], whatever is asked or noted after it. */
internal fun isCallback(address: String, callback: String): Boolean {
    fun place(value: String): String {
        val plain = value.substringBefore('#').substringBefore('?').trimEnd('/')
        val path = plain.indexOf('/', plain.indexOf("://") + 3).takeIf { it >= 0 } ?: plain.length
        return plain.substring(0, path).lowercase() + plain.substring(path)
    }
    return place(address) == place(callback)
}
