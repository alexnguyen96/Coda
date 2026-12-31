package com.zarz.mornye

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.MutableContextWrapper
import android.media.AudioManager
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.core.content.ContextCompat
import androidx.webkit.Profile
import androidx.webkit.ProfileStore
import androidx.webkit.ScriptHandler
import androidx.webkit.UserAgentMetadata
import androidx.webkit.WebSettingsCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONTokener
import java.io.ByteArrayInputStream

/**
 * The web player of a music service, which plays its songs by itself in this app. It belongs to the
 * app and not to an Activity, so it goes on while nothing of the app is seen. A platform view shows
 * it for as long as the listener signs in on it.
 */
class PlayerPagePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private lateinit var channel: MethodChannel
    private var page: PlayerPage? = null

    /** The view that shows the page now. */
    private var frame: PageFrame? = null

    /** Android's own player hears about it, a page does not: the music would go on out loud. */
    private val unplugged = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            page?.mute(true)
            channel.invokeMethod("unplugged", null)
        }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler(this)
        binding.platformViewRegistry.registerViewFactory(VIEW_TYPE, Factory())
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        close()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        // Any of this throws on a phone without a web view, or while it is being updated.
        try {
            when (call.method) {
                "open" -> {
                    open(
                        call.argument<String>("address")!!,
                        call.argument<String>("account").orEmpty(),
                        call.argument<List<String>>("blocked").orEmpty(),
                        call.argument<String>("script").orEmpty(),
                        call.argument<List<String>>("sites").orEmpty(),
                    )
                    result.success(null)
                }
                "close" -> {
                    close()
                    result.success(null)
                }
                // Whether it could be done here.
                "mute" -> result.success(page?.mute(call.arguments as Boolean) ?: false)
                "run" -> {
                    val page = page
                    if (page == null) result.error("closed", "No page is open", null)
                    else page.run(call.arguments as String, result::success)
                }
                "hasCookie" -> {
                    val cookies = cookies(call.argument<String>("account").orEmpty())
                    result.success(
                        hasCookie(cookies.getCookie(call.argument<String>("site")), call.argument<String>("name")!!),
                    )
                }
                // What the page itself would send to the site.
                "cookies" -> {
                    val cookies = cookies(call.argument<String>("account").orEmpty())
                    result.success(cookies.getCookie(call.argument<String>("site")))
                }
                "forget" -> {
                    val account = call.argument<String>("account").orEmpty()
                    if (page?.account == account) close()
                    cookies(account).removeAllCookies(null)
                    (profile(account)?.webStorage ?: WebStorage.getInstance()).deleteAllData()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (error: RuntimeException) {
            result.error("unavailable", error.message, null)
        }
    }

    private fun open(
        address: String,
        account: String,
        blocked: List<String>,
        script: String,
        sites: List<String>,
    ) {
        // A page keeps the account it began with.
        if (page?.account != account) close()
        val page = page ?: PlayerPage(context, account, ::tell).also {
            page = it
            ContextCompat.registerReceiver(
                context,
                unplugged,
                IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
            frame?.take(it)
        }
        page.follow(blocked, script, sites)
        page.open(address)
    }

    private fun close() {
        val page = page ?: return
        this.page = null
        context.unregisterReceiver(unplugged)
        page.close()
    }

    private fun tell(event: String, about: String?) {
        if (event == "gone") close()
        channel.invokeMethod(event, about)
    }

    private inner class Factory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
        override fun create(context: Context, viewId: Int, args: Any?): PlatformView = PageFrame(context).also {
            frame = it
            page?.let(it::take)
        }
    }

    private inner class PageFrame(context: Context) : PlatformView {
        private val view = FrameLayout(context)

        override fun getView(): View = view

        fun take(page: PlayerPage) = page.showIn(view)

        override fun dispose() {
            if (frame !== this) return
            frame = null
            page?.hide()
        }
    }

    companion object {
        const val CHANNEL = "com.zarz.mornye/player_page"
        const val VIEW_TYPE = "$CHANNEL/view"

        /**
         * Keeps the sign-in of an [account] apart from the others, and from what extensions open, which is
         * forgotten each time. An older web view has one for all.
         */
        internal fun profile(account: String): Profile? =
            if (WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) {
                ProfileStore.getInstance().getOrCreateProfile("player_page_$account")
            } else {
                null
            }

        private fun cookies(account: String): CookieManager =
            profile(account)?.cookieManager ?: CookieManager.getInstance()
    }
}

private class PlayerPage(
    private val context: Context,
    val account: String,
    private val tell: (String, String?) -> Unit,
) {
    /** A web view keeps its context, and needs the one of the view it is in to show a menu. */
    private val around = MutableContextWrapper(context)
    private val web = WebView(around)

    /** Read by a thread of the web view. */
    @Volatile
    private var blocked = emptyList<String>()
    private var script = ""
    private var scripted: ScriptHandler? = null

    init {
        PlayerPagePlugin.profile(account)?.let { WebViewCompat.setProfile(web, it.name) }
        prepare()
        hide()
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun prepare() {
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            // The song starts because the listener chose it outside the page.
            mediaPlaybackRequiresUserGesture = false
            useWideViewPort = true
            loadWithOverviewMode = true
            allowFileAccess = false
            allowContentAccess = false
            setGeolocationEnabled(false)
            // To a phone the services only offer their app.
            userAgentString = desktopAgent(userAgentString)
        }
        if (WebViewFeature.isFeatureSupported(WebViewFeature.USER_AGENT_METADATA)) {
            val said = WebSettingsCompat.getUserAgentMetadata(web.settings)
            WebSettingsCompat.setUserAgentMetadata(
                web.settings,
                UserAgentMetadata.Builder(said).setMobile(false).setPlatform("Linux").setPlatformVersion("").setModel("")
                    .build(),
            )
        }
        web.webViewClient = Client()
        web.webChromeClient = Chrome()
    }

    /** What the page may not load, and the [script] that runs on its [sites] before their own. */
    fun follow(blocked: List<String>, script: String, sites: List<String>) {
        this.blocked = blocked
        if (script == this.script) return
        this.script = script
        scripted?.remove()
        scripted = if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
            WebViewCompat.addDocumentStartJavaScript(web, script, sites.toSet())
        } else {
            null
        }
    }

    fun open(address: String) = web.loadUrl(address)

    fun run(script: String, answer: (String?) -> Unit) = web.evaluateJavascript(script) { value ->
        answer(runCatching { JSONTokener(value).nextValue() as? String }.getOrNull())
    }

    fun mute(on: Boolean): Boolean {
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.MUTE_AUDIO)) return false
        WebViewCompat.setAudioMuted(web, on)
        return true
    }

    fun showIn(frame: FrameLayout) {
        leave()
        around.setBaseContext(frame.context)
        frame.addView(web, FrameLayout.LayoutParams(MATCH, MATCH))
    }

    /** A page in no window counts as seen, so it is not slowed down. */
    fun hide() {
        leave()
        around.setBaseContext(context)
        web.measure(
            View.MeasureSpec.makeMeasureSpec(WIDTH, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(HEIGHT, View.MeasureSpec.EXACTLY),
        )
        web.layout(0, 0, WIDTH, HEIGHT)
    }

    fun close() {
        leave()
        web.destroy()
    }

    private fun leave() {
        (web.parent as? ViewGroup)?.removeView(web)
    }

    private inner class Client : WebViewClient() {
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
            request.url.scheme != "https"

        /** Runs on a thread of the web view. */
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            if (!isBlocked(request.url.host.orEmpty(), request.url.path.orEmpty(), blocked)) return null
            return WebResourceResponse("text/plain", "utf-8", 403, "Blocked", ALLOWED, ByteArrayInputStream(ByteArray(0)))
        }

        override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) = tell("address", url)

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (request.isForMainFrame) tell("failed", error.description.toString())
        }

        /** Without this the whole app ends with the page. */
        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            tell("gone", null)
            return true
        }
    }

    private inner class Chrome : WebChromeClient() {
        /** The songs are protected; the page asks before it plays one. It gets nothing else. */
        override fun onPermissionRequest(request: PermissionRequest) {
            if (PermissionRequest.RESOURCE_PROTECTED_MEDIA_ID in request.resources) {
                request.grant(arrayOf(PermissionRequest.RESOURCE_PROTECTED_MEDIA_ID))
            } else {
                request.deny()
            }
        }
    }

    private companion object {
        const val MATCH = ViewGroup.LayoutParams.MATCH_PARENT
        const val WIDTH = 1280
        const val HEIGHT = 800

        /** Lets the page see the refusal instead of a broken connection. */
        val ALLOWED = mapOf("Access-Control-Allow-Origin" to "*")
    }
}

/** What a browser that asks for the desktop site calls itself, from [agent] of the web view. */
internal fun desktopAgent(agent: String): String = agent
    .replaceFirst(Regex("\\([^)]*\\)"), "(X11; Linux x86_64)")
    .replace(Regex(" (?:Version/\\S+|Mobile)(?= )"), "")

/**
 * Whether one of [rules] is about [path] on [host]. A rule is a host with all below it, and what the
 * path starts with where it names one: `example.com` or `example.com/ads/`.
 */
internal fun isBlocked(host: String, path: String, rules: List<String>): Boolean = rules.any { rule ->
    val site = rule.substringBefore('/')
    (host.equals(site, ignoreCase = true) || host.endsWith(".$site", ignoreCase = true)) &&
        path.startsWith(rule.substring(site.length))
}

/** Whether the [cookies] of a site, as `a=1; b=2`, have one called [name] with something in it. */
internal fun hasCookie(cookies: String?, name: String): Boolean =
    cookies.orEmpty().split(';').any { it.trim().startsWith("$name=") && it.trim().length > name.length + 1 }
