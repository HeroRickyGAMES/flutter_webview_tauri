import 'package:flutter/foundation.dart';

import 'controller.dart';

/// How aggressively the native WebView should trade speed for RAM.
///
/// The plugin always uses the operating-system WebView (WebView2, WebKitGTK,
/// Android WebView or the browser on Web). It never bundles Chromium.
enum TauriWebViewMemoryMode {
  /// Suspends rendering, lowers the renderer priority and trims caches when the
  /// view is not visible. Recommended default for apps with several WebViews.
  low,

  /// Keeps the view alive and only pauses timers/rendering. Good for pages that
  /// must keep audio playing or that need a fast resume.
  balanced,

  /// Never suspends or trims. Use only for a single, always-visible WebView.
  performance,
}

/// Settings applied when a [TauriWebView] is created.
@immutable
class TauriWebViewSettings {
  const TauriWebViewSettings({
    this.javaScriptEnabled = true,
    this.transparentBackground = false,
    this.debuggingEnabled = false,
    this.mediaPlaybackRequiresUserGesture = true,
    this.allowFileAccess = false,
    this.allowContentAccess = false,
    this.domStorageEnabled = true,
    this.userAgent,
    this.memoryMode = TauriWebViewMemoryMode.low,
    this.incognito = false,
    this.dataDirectory,
    this.backgroundColor = 0xFFFFFFFF,
    this.interceptNavigation = false,
    this.cacheEnabled = true,
    this.webSandbox = const <String>[],
    this.webAllow,
    this.webReferrerPolicy,
    this.extra = const <String, String>{},
  });

  /// Enables JavaScript. Disabling it saves a lot of memory on simple pages.
  final bool javaScriptEnabled;

  /// Renders the page background transparent. Requires platform support.
  final bool transparentBackground;

  /// Enables remote debugging (DevTools / Safari Web Inspector).
  final bool debuggingEnabled;

  /// Android: whether media playback needs a user gesture.
  final bool mediaPlaybackRequiresUserGesture;

  /// Android: allows `file://` URLs.
  final bool allowFileAccess;

  /// Android: allows `content://` URLs.
  final bool allowContentAccess;

  /// Android: enables DOM storage (localStorage/sessionStorage).
  final bool domStorageEnabled;

  /// Custom user agent. `null` keeps the engine default.
  final String? userAgent;

  /// Low-memory policy. See [TauriWebViewMemoryMode].
  final TauriWebViewMemoryMode memoryMode;

  /// Uses an ephemeral (private) browsing context when supported.
  final bool incognito;

  /// Directory used for the browser profile/cache on desktop.
  final String? dataDirectory;

  /// Background color encoded as `0xAARRGGBB`.
  final int backgroundColor;

  /// When `true`, navigations are intercepted and sent to
  /// [TauriWebViewCallbacks.onNavigationRequest] before they happen.
  ///
  /// [TauriWebView] turns this on automatically when `onNavigationRequest` is
  /// provided. It is exposed here for advanced use.
  final bool interceptNavigation;

  /// Enables the HTTP cache. Disable it for memory-constrained apps.
  final bool cacheEnabled;

  /// Web only: iframe `sandbox` tokens. Empty means "no sandbox attribute".
  final List<String> webSandbox;

  /// Web only: iframe `allow` attribute (for example
  /// `"clipboard-read; clipboard-write"`).
  final String? webAllow;

  /// Web only: iframe `referrerpolicy` attribute.
  final String? webReferrerPolicy;

  /// Extra implementation-specific flags. Ignored by implementations that do
  /// not understand them.
  final Map<String, String> extra;

  TauriWebViewSettings copyWith({
    bool? javaScriptEnabled,
    bool? transparentBackground,
    bool? debuggingEnabled,
    bool? mediaPlaybackRequiresUserGesture,
    bool? allowFileAccess,
    bool? allowContentAccess,
    bool? domStorageEnabled,
    String? userAgent,
    TauriWebViewMemoryMode? memoryMode,
    bool? incognito,
    String? dataDirectory,
    int? backgroundColor,
    bool? interceptNavigation,
    bool? cacheEnabled,
    List<String>? webSandbox,
    String? webAllow,
    String? webReferrerPolicy,
    Map<String, String>? extra,
  }) {
    return TauriWebViewSettings(
      javaScriptEnabled: javaScriptEnabled ?? this.javaScriptEnabled,
      transparentBackground: transparentBackground ?? this.transparentBackground,
      debuggingEnabled: debuggingEnabled ?? this.debuggingEnabled,
      mediaPlaybackRequiresUserGesture: mediaPlaybackRequiresUserGesture ??
          this.mediaPlaybackRequiresUserGesture,
      allowFileAccess: allowFileAccess ?? this.allowFileAccess,
      allowContentAccess: allowContentAccess ?? this.allowContentAccess,
      domStorageEnabled: domStorageEnabled ?? this.domStorageEnabled,
      userAgent: userAgent ?? this.userAgent,
      memoryMode: memoryMode ?? this.memoryMode,
      incognito: incognito ?? this.incognito,
      dataDirectory: dataDirectory ?? this.dataDirectory,
      backgroundColor: backgroundColor ?? this.backgroundColor,
      interceptNavigation: interceptNavigation ?? this.interceptNavigation,
      cacheEnabled: cacheEnabled ?? this.cacheEnabled,
      webSandbox: webSandbox ?? this.webSandbox,
      webAllow: webAllow ?? this.webAllow,
      webReferrerPolicy: webReferrerPolicy ?? this.webReferrerPolicy,
      extra: extra ?? this.extra,
    );
  }

  Map<String, dynamic> toMap() {
    return <String, dynamic>{
      'javaScriptEnabled': javaScriptEnabled,
      'transparentBackground': transparentBackground,
      'debuggingEnabled': debuggingEnabled,
      'mediaPlaybackRequiresUserGesture': mediaPlaybackRequiresUserGesture,
      'allowFileAccess': allowFileAccess,
      'allowContentAccess': allowContentAccess,
      'domStorageEnabled': domStorageEnabled,
      'userAgent': userAgent,
      'memoryMode': memoryMode.name,
      'incognito': incognito,
      'dataDirectory': dataDirectory,
      'backgroundColor': backgroundColor,
      'interceptNavigation': interceptNavigation,
      'cacheEnabled': cacheEnabled,
      'webSandbox': webSandbox,
      'webAllow': webAllow,
      'webReferrerPolicy': webReferrerPolicy,
      'extra': extra,
    };
  }
}

/// Console message produced by page JavaScript.
@immutable
class TauriConsoleMessage {
  const TauriConsoleMessage({
    required this.level,
    required this.message,
    this.source,
    this.line = 0,
  });

  factory TauriConsoleMessage.fromMap(Map<String, dynamic> map) {
    return TauriConsoleMessage(
      level: map['level'] as String? ?? 'log',
      message: map['message'] as String? ?? '',
      source: map['source'] as String?,
      line: (map['line'] as num?)?.toInt() ?? 0,
    );
  }

  /// `log`, `info`, `warning` or `error`.
  final String level;
  final String message;
  final String? source;
  final int line;

  @override
  String toString() => '[$level] $message';
}

/// Error reported by the native WebView.
@immutable
class TauriWebViewError {
  const TauriWebViewError({
    required this.code,
    required this.description,
    this.url,
    this.isFatal = false,
  });

  factory TauriWebViewError.fromMap(Map<String, dynamic> map) {
    return TauriWebViewError(
      code: (map['code'] as num?)?.toInt() ?? -1,
      description: map['description'] as String? ?? 'Unknown WebView error',
      url: map['url'] as String?,
      isFatal: map['isFatal'] as bool? ?? false,
    );
  }

  final int code;
  final String description;
  final String? url;
  final bool isFatal;

  @override
  String toString() => 'TauriWebViewError($code, $description, $url)';
}

/// Snapshot of the native WebView bookkeeping.
@immutable
class TauriWebViewMemoryInfo {
  const TauriWebViewMemoryInfo({
    required this.engine,
    required this.liveViews,
    this.suspendedViews = 0,
  });

  static const TauriWebViewMemoryInfo unknown = TauriWebViewMemoryInfo(
    engine: 'unknown',
    liveViews: 0,
  );

  /// Engine name, for example `webview2`, `webkitgtk`, `android-webview` or
  /// `iframe`.
  final String engine;
  final int liveViews;
  final int suspendedViews;

  @override
  String toString() =>
      'TauriWebViewMemoryInfo(engine: $engine, live: $liveViews, '
      'suspended: $suspendedViews)';
}

/// Mutable callback bag shared between the widget and the platform
/// implementation. The platform implementation keeps a reference, so updating
/// a callback on rebuild does not recreate the native WebView.
class TauriWebViewCallbacks {
  ValueChanged<String>? onPageStarted;
  ValueChanged<String>? onPageFinished;
  ValueChanged<int>? onProgress;
  ValueChanged<String>? onTitleChanged;
  ValueChanged<String>? onUrlChanged;
  ValueChanged<TauriConsoleMessage>? onConsoleMessage;
  ValueChanged<TauriWebViewError>? onError;
  ValueChanged<TauriWebViewController>? onCreated;
  ValueChanged<String>? onRenderProcessGone;

  /// Called before a navigation. Return `true` to allow it.
  ///
  /// Implementations that cannot intercept a navigation synchronously (Web)
  /// ignore this callback.
  bool Function(String url)? onNavigationRequest;

  /// JavaScript -> Dart messages sent through `window.tauriWebView.postMessage`.
  void Function(String channel, String message)? onMessage;
}

/// Everything needed to create one native WebView instance.
@immutable
class TauriWebViewCreationParams {
  const TauriWebViewCreationParams({
    required this.id,
    required this.callbacks,
    this.initialUrl,
    this.initialHtml,
    this.baseUrl,
    this.initialHeaders = const <String, String>{},
    this.settings = const TauriWebViewSettings(),
  });

  /// Stable, app-wide unique id. It never changes during the widget lifetime.
  final int id;
  final String? initialUrl;
  final String? initialHtml;
  final String? baseUrl;
  final Map<String, String> initialHeaders;
  final TauriWebViewSettings settings;
  final TauriWebViewCallbacks callbacks;

  TauriWebViewCreationParams copyWith({
    TauriWebViewCallbacks? callbacks,
    TauriWebViewSettings? settings,
  }) {
    return TauriWebViewCreationParams(
      id: id,
      callbacks: callbacks ?? this.callbacks,
      initialUrl: initialUrl,
      initialHtml: initialHtml,
      baseUrl: baseUrl,
      initialHeaders: initialHeaders,
      settings: settings ?? this.settings,
    );
  }

  Map<String, dynamic> toMap() {
    return <String, dynamic>{
      'id': id,
      'initialUrl': initialUrl,
      'initialHtml': initialHtml,
      'baseUrl': baseUrl,
      'headers': initialHeaders,
      'settings': settings.toMap(),
    };
  }
}
