package dev.tauriwebview.android

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.webkit.ConsoleMessage
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView
import org.json.JSONObject

/**
 * One Android WebView hosted in a Flutter platform view.
 *
 * Low-memory behaviour:
 *  - Surface/Hybrid Composition (no texture copy);
 *  - renderer priority is WAIVED while the view is paused;
 *  - `onPause`/`onResume` suspend timers;
 *  - application trim-memory events clear caches in `low` mode;
 *  - the WebView is destroyed as soon as the widget is disposed.
 */
@SuppressLint("SetJavaScriptEnabled", "ViewConstructor")
class TauriWebViewPlatformView(
    private val context: Context,
    messenger: BinaryMessenger,
    private val viewId: Int,
    private val params: Map<*, *>,
    private val onDisposed: () -> Unit,
) : PlatformView, MethodChannel.MethodCallHandler {

    companion object {
        const val VIEW_TYPE = "dev.tauriwebview/webview"
        private const val CHANNEL_PREFIX = "dev.tauriwebview/view_"
        private const val JS_INTERFACE = "__TAURI_WEBVIEW_POST__"

        private const val BRIDGE_SCRIPT = """
            (function () {
              if (window.tauriWebView) { return; }
              window.tauriWebView = {
                postMessage: function (channel, message) {
                  try {
                    window.$JS_INTERFACE(JSON.stringify({
                      channel: channel,
                      message: message
                    }));
                  } catch (e) {}
                },
                onMessage: function (handler) {
                  window.addEventListener('tauriwebview:message', function (event) {
                    handler(event.detail.channel, event.detail.message);
                  });
                }
              };
            })();
        """
    }

    private val container = FrameLayout(context).apply {
        layoutParams = ViewGroup.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
    }
    private val channel = MethodChannel(messenger, "$CHANNEL_PREFIX$viewId")
    private val mainHandler = Handler(Looper.getMainLooper())

    private var webView: WebView? = null
    private var disposed = false
    private var explicitPaused = false
    private var hostPaused = false
    private var allowedNextUrl: String? = null

    private val settingsMap: Map<*, *> =
        (params["settings"] as? Map<*, *>) ?: emptyMap<Any, Any>()
    private val initialUrl: String? = params["initialUrl"] as? String
    private val initialHtml: String? = params["initialHtml"] as? String
    private val baseUrl: String? = params["baseUrl"] as? String
    private val initialHeaders: Map<String, String> =
        (params["headers"] as? Map<*, *>)
            ?.entries
            ?.associate { it.key.toString() to it.value.toString() }
            ?: emptyMap()

    private val memoryMode: String =
        settingsMap["memoryMode"] as? String ?: "low"
    private val interceptNavigation: Boolean =
        settingsMap["interceptNavigation"] as? Boolean ?: false
    private val javaScriptEnabled: Boolean =
        settingsMap["javaScriptEnabled"] as? Boolean ?: true
    private val domStorageEnabled: Boolean =
        settingsMap["domStorageEnabled"] as? Boolean ?: true
    private val allowFileAccess: Boolean =
        settingsMap["allowFileAccess"] as? Boolean ?: false
    private val allowContentAccess: Boolean =
        settingsMap["allowContentAccess"] as? Boolean ?: false
    private val mediaPlaybackRequiresUserGesture: Boolean =
        settingsMap["mediaPlaybackRequiresUserGesture"] as? Boolean ?: true
    private val cacheEnabled: Boolean =
        settingsMap["cacheEnabled"] as? Boolean ?: true
    private val transparentBackground: Boolean =
        settingsMap["transparentBackground"] as? Boolean ?: false
    private val debuggingEnabled: Boolean =
        settingsMap["debuggingEnabled"] as? Boolean ?: false
    private val customUserAgent: String? =
        settingsMap["userAgent"] as? String
    private val backgroundColor: Int =
        (settingsMap["backgroundColor"] as? Number)?.toInt() ?: Color.WHITE

    private var lastUrl: String? = initialUrl
    private var lastHtml: String? = initialHtml

    init {
        channel.setMethodCallHandler(this)
        createWebView()
    }

    override fun getView(): View = container

    @SuppressLint("SetJavaScriptEnabled")
    private fun createWebView() {
        if (disposed) {
            return
        }
        if (debuggingEnabled) {
            WebView.setWebContentsDebuggingEnabled(true)
        }
        val wv = WebView(context)
        wv.layoutParams = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
        wv.setBackgroundColor(
            if (transparentBackground) Color.TRANSPARENT else backgroundColor,
        )
        wv.settings.apply {
            javaScriptEnabled = this@TauriWebViewPlatformView.javaScriptEnabled
            domStorageEnabled = this@TauriWebViewPlatformView.domStorageEnabled
            allowFileAccess = this@TauriWebViewPlatformView.allowFileAccess
            allowContentAccess = this@TauriWebViewPlatformView.allowContentAccess
            mediaPlaybackRequiresUserGesture =
                this@TauriWebViewPlatformView.mediaPlaybackRequiresUserGesture
            cacheMode = if (cacheEnabled) {
                WebSettings.LOAD_DEFAULT
            } else {
                WebSettings.LOAD_NO_CACHE
            }
            setSupportZoom(false)
            builtInZoomControls = false
            displayZoomControls = false
            loadsImagesAutomatically = true
            javaScriptCanOpenWindowsAutomatically = false
            databaseEnabled = false
            userAgentString = customUserAgent ?: WebSettings.getDefaultUserAgent(context)
        }
        wv.webViewClient = TauriWebViewClient()
        wv.webChromeClient = TauriWebChromeClient()
        wv.addJavascriptInterface(Bridge(), JS_INTERFACE)
        container.addView(wv)
        webView = wv

        val html = lastHtml
        val url = lastUrl ?: "about:blank"
        if (html != null) {
            wv.loadDataWithBaseURL(
                baseUrl ?: "about:blank",
                html,
                "text/html",
                "UTF-8",
                null,
            )
        } else {
            allowedNextUrl = url
            wv.loadUrl(url, initialHeaders)
        }
        applyVisibilityAndPriority()
    }

    private fun ensureWebView(): WebView? {
        if (webView == null && !disposed) {
            createWebView()
        }
        return webView
    }

    private fun destroyWebView() {
        val wv = webView ?: return
        webView = null
        try {
            wv.stopLoading()
        } catch (_: Throwable) {
        }
        try {
            wv.loadUrl("about:blank")
        } catch (_: Throwable) {
        }
        try {
            wv.removeJavascriptInterface(JS_INTERFACE)
        } catch (_: Throwable) {
        }
        try {
            wv.clearHistory()
        } catch (_: Throwable) {
        }
        try {
            wv.removeAllViews()
        } catch (_: Throwable) {
        }
        try {
            wv.destroy()
        } catch (_: Throwable) {
        }
        container.removeAllViews()
    }

    private fun applyVisibilityAndPriority() {
        val active = !explicitPaused && !hostPaused && !disposed
        container.visibility = if (active) View.VISIBLE else View.INVISIBLE
        val wv = webView ?: return
        if (active) {
            wv.onResume()
        } else {
            wv.onPause()
        }
        setRendererPriority(active)
    }

    private fun setRendererPriority(active: Boolean) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return
        }
        val wv = webView ?: return
        wv.setRendererPriorityPolicy(
            if (active) {
                WebView.RENDERER_PRIORITY_BOUND
            } else {
                WebView.RENDERER_PRIORITY_WAIVED
            },
            true,
        )
    }

    private fun sendEvent(event: Map<String, Any?>) {
        if (disposed) {
            return
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            channel.invokeMethod("event", event)
        } else {
            mainHandler.post { channel.invokeMethod("event", event) }
        }
    }

    private fun injectBridge() {
        webView?.evaluateJavascript(BRIDGE_SCRIPT, null)
    }

    private fun postMessageToWeb(channelName: String, message: String) {
        val js = "window.dispatchEvent(new CustomEvent('tauriwebview:message'," +
            "{detail:{channel:${JSONObject.quote(channelName)}," +
            "message:${JSONObject.quote(message)}}}));"
        webView?.evaluateJavascript(js, null)
    }

    private fun trim() {
        val wv = webView ?: return
        try {
            wv.clearCache(false)
        } catch (_: Throwable) {
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                wv.setRendererPriorityPolicy(WebView.RENDERER_PRIORITY_WAIVED, true)
            } catch (_: Throwable) {
            }
        }
    }

    fun onTrimMemory(level: Int) {
        sendEvent(mapOf("type" to "memoryPressure", "level" to level))
        if (memoryMode == "low" &&
            level >= android.content.ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW
        ) {
            trim()
        }
    }

    fun onLowMemory() {
        sendEvent(mapOf("type" to "memoryPressure", "level" to 80))
        trim()
    }

    fun onHostPaused() {
        hostPaused = true
        applyVisibilityAndPriority()
    }

    fun onHostResumed() {
        hostPaused = false
        ensureWebView()
        applyVisibilityAndPriority()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "loadUrl" -> {
                val url = call.argument<String>("url")
                if (url == null) {
                    result.error("bad_args", "loadUrl requires a url", null)
                    return
                }
                val arguments = call.arguments as? Map<*, *>
                val headers = (arguments?.get("headers") as? Map<*, *>)
                    ?.entries
                    ?.associate { it.key.toString() to it.value.toString() }
                    ?: emptyMap()
                lastHtml = null
                lastUrl = url
                allowedNextUrl = url
                ensureWebView()?.loadUrl(url, headers)
                result.success(null)
            }
            "loadHtml" -> {
                val html = call.argument<String>("html") ?: ""
                val base = call.argument<String>("baseUrl")
                lastHtml = html
                ensureWebView()?.loadDataWithBaseURL(
                    base ?: "about:blank",
                    html,
                    "text/html",
                    "UTF-8",
                    null,
                )
                result.success(null)
            }
            "reload" -> {
                ensureWebView()?.reload()
                result.success(null)
            }
            "goBack" -> {
                val wv = webView
                if (wv?.canGoBack() == true) {
                    wv.goBack()
                }
                result.success(null)
            }
            "goForward" -> {
                val wv = webView
                if (wv?.canGoForward() == true) {
                    wv.goForward()
                }
                result.success(null)
            }
            "canGoBack" -> result.success(webView?.canGoBack() ?: false)
            "canGoForward" -> result.success(webView?.canGoForward() ?: false)
            "getUrl" -> result.success(webView?.url)
            "getTitle" -> result.success(webView?.title)
            "evaluateJavascript" -> {
                val javascript = call.argument<String>("javascript") ?: ""
                val wv = ensureWebView()
                if (wv == null) {
                    result.success(null)
                    return
                }
                wv.evaluateJavascript(javascript) { value ->
                    result.success(value)
                }
            }
            "setUserAgent" -> {
                val userAgent = call.argument<String>("userAgent")
                ensureWebView()?.settings?.userAgentString =
                    userAgent ?: WebSettings.getDefaultUserAgent(context)
                result.success(null)
            }
            "setJavaScriptEnabled" -> {
                val enabled = call.argument<Boolean>("enabled") ?: true
                ensureWebView()?.settings?.javaScriptEnabled = enabled
                result.success(null)
            }
            "clearCache" -> {
                webView?.clearCache(true)
                result.success(null)
            }
            "clearCookies" -> {
                val manager = CookieManager.getInstance()
                manager.removeAllCookies(null)
                manager.flush()
                result.success(null)
            }
            "setPaused" -> {
                explicitPaused = call.argument<Boolean>("paused") ?: false
                ensureWebView()
                applyVisibilityAndPriority()
                result.success(null)
            }
            "trimMemory" -> {
                trim()
                result.success(null)
            }
            "postMessage" -> {
                val name = call.argument<String>("channel") ?: ""
                val message = call.argument<String>("message") ?: ""
                postMessageToWeb(name, message)
                result.success(null)
            }
            "continueNavigation" -> {
                val url = call.argument<String>("url")
                if (url != null) {
                    allowedNextUrl = url
                    lastUrl = url
                    lastHtml = null
                    ensureWebView()?.loadUrl(url)
                }
                result.success(null)
            }
            "dispose" -> {
                dispose()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    override fun dispose() {
        if (disposed) {
            return
        }
        disposed = true
        channel.setMethodCallHandler(null)
        destroyWebView()
        onDisposed()
    }

    private inner class Bridge {
        @JavascriptInterface
        fun postMessage(payload: String) {
            try {
                val json = JSONObject(payload)
                sendEvent(
                    mapOf(
                        "type" to "message",
                        "channel" to json.optString("channel"),
                        "message" to json.optString("message"),
                    ),
                )
            } catch (_: Throwable) {
                // Ignore malformed messages from page scripts.
            }
        }
    }

    private inner class TauriWebViewClient : WebViewClient() {
        override fun shouldOverrideUrlLoading(
            view: WebView?,
            request: WebResourceRequest?,
        ): Boolean {
            val url = request?.url?.toString() ?: return false
            if (!interceptNavigation) {
                return false
            }
            if (allowedNextUrl != null && allowedNextUrl == url) {
                allowedNextUrl = null
                return false
            }
            val previous = lastUrl
            if (previous != null &&
                url.substringBefore('#') == previous.substringBefore('#') &&
                url.contains('#')
            ) {
                return false
            }
            sendEvent(mapOf("type" to "navigationRequest", "url" to url))
            return true
        }

        override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
            allowedNextUrl = null
            if (url != null) {
                lastUrl = url
            }
            sendEvent(mapOf("type" to "pageStarted", "url" to (url ?: "")))
        }

        override fun onPageFinished(view: WebView?, url: String?) {
            if (url != null) {
                lastUrl = url
            }
            sendEvent(mapOf("type" to "pageFinished", "url" to (url ?: "")))
            injectBridge()
        }

        override fun doUpdateVisitedHistory(
            view: WebView?,
            url: String?,
            isReload: Boolean,
        ) {
            if (url != null) {
                lastUrl = url
                sendEvent(mapOf("type" to "urlChanged", "url" to url))
            }
        }

        override fun onReceivedError(
            view: WebView?,
            request: WebResourceRequest?,
            error: WebResourceError?,
        ) {
            if (request?.isForMainFrame != true) {
                return
            }
            sendEvent(
                mapOf(
                    "type" to "error",
                    "code" to (error?.errorCode ?: -1),
                    "description" to (error?.description?.toString() ?: "Unknown"),
                    "url" to (request.url?.toString() ?: ""),
                    "isFatal" to ((error?.errorCode ?: 0) < 0),
                ),
            )
        }

        override fun onRenderProcessGone(
            view: WebView?,
            detail: android.webkit.RenderProcessGoneDetail?,
        ): Boolean {
            sendEvent(
                mapOf(
                    "type" to "renderProcessGone",
                    "reason" to if (detail?.didCrash() == true) {
                        "renderer crashed"
                    } else {
                        "renderer killed by the system"
                    },
                ),
            )
            if (view != null) {
                container.removeView(view)
                view.destroy()
            }
            webView = null
            return true
        }
    }

    private inner class TauriWebChromeClient : WebChromeClient() {
        override fun onProgressChanged(view: WebView?, newProgress: Int) {
            sendEvent(mapOf("type" to "progress", "progress" to newProgress))
        }

        override fun onReceivedTitle(view: WebView?, title: String?) {
            if (title != null) {
                sendEvent(mapOf("type" to "titleChanged", "title" to title))
            }
        }

        override fun onConsoleMessage(consoleMessage: ConsoleMessage?): Boolean {
            if (consoleMessage == null) {
                return true
            }
            val level = when (consoleMessage.messageLevel()) {
                ConsoleMessage.MessageLevel.ERROR -> "error"
                ConsoleMessage.MessageLevel.WARNING -> "warning"
                ConsoleMessage.MessageLevel.DEBUG -> "debug"
                else -> "log"
            }
            sendEvent(
                mapOf(
                    "type" to "consoleMessage",
                    "message" to mapOf(
                        "level" to level,
                        "message" to consoleMessage.message(),
                        "source" to consoleMessage.sourceId(),
                        "line" to consoleMessage.lineNumber(),
                    ),
                ),
            )
            return true
        }
    }
}
