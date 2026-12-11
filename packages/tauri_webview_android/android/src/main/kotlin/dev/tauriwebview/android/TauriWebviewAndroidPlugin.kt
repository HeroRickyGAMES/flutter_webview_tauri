package dev.tauriwebview.android

import android.app.Application
import android.content.ComponentCallbacks2
import android.content.res.Configuration
import android.os.Bundle
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * Registers the Android WebView platform view and forwards app-level lifecycle
 * events (trim memory, activity pause/resume) to every live WebView.
 */
class TauriWebviewAndroidPlugin :
    FlutterPlugin,
    Application.ActivityLifecycleCallbacks,
    ComponentCallbacks2 {

    private var messenger: BinaryMessenger? = null
    private var application: Application? = null
    private val views = mutableMapOf<Int, TauriWebViewPlatformView>()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        messenger = binding.binaryMessenger
        val app = binding.applicationContext as? Application
        application = app
        app?.registerComponentCallbacks(this)
        app?.registerActivityLifecycleCallbacks(this)
        binding.platformViewRegistry.registerViewFactory(
            TauriWebViewPlatformView.VIEW_TYPE,
            TauriWebViewFactory(binding.binaryMessenger, views),
        )
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        application?.unregisterComponentCallbacks(this)
        application?.unregisterActivityLifecycleCallbacks(this)
        application = null
        messenger = null
        views.values.toList().forEach { it.dispose() }
        views.clear()
    }

    override fun onTrimMemory(level: Int) {
        views.values.toList().forEach { it.onTrimMemory(level) }
    }

    override fun onLowMemory() {
        views.values.toList().forEach { it.onLowMemory() }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {}

    override fun onActivityCreated(activity: android.app.Activity, savedInstanceState: Bundle?) {}
    override fun onActivityStarted(activity: android.app.Activity) {}

    override fun onActivityResumed(activity: android.app.Activity) {
        views.values.toList().forEach { it.onHostResumed() }
    }

    override fun onActivityPaused(activity: android.app.Activity) {
        views.values.toList().forEach { it.onHostPaused() }
    }

    override fun onActivityStopped(activity: android.app.Activity) {}
    override fun onActivitySaveInstanceState(activity: android.app.Activity, outState: Bundle) {}
    override fun onActivityDestroyed(activity: android.app.Activity) {}
}

class TauriWebViewFactory(
    private val messenger: BinaryMessenger,
    private val views: MutableMap<Int, TauriWebViewPlatformView>,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {

    override fun create(
        context: android.content.Context,
        viewId: Int,
        args: Any?,
    ): io.flutter.plugin.platform.PlatformView {
        val params = args as? Map<*, *> ?: emptyMap<Any, Any>()
        val logicalId = (params["id"] as? Number)?.toInt() ?: viewId
        val view = TauriWebViewPlatformView(
            context = context,
            messenger = messenger,
            viewId = logicalId,
            params = params,
        ) {
            views.remove(logicalId)
        }
        views[logicalId] = view
        return view
    }
}
