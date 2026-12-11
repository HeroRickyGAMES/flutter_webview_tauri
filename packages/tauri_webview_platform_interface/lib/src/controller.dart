import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'models.dart';

/// Controls one WebView instance created by [TauriWebViewPlatform].
///
/// Calls made before the native view is ready are queued and complete after
/// [ready]. This lets apps call [loadUrl] immediately from `initState` without
/// worrying about platform-view timing.
abstract class TauriWebViewController {
  TauriWebViewController(this.params);

  /// The parameters used to create this view.
  final TauriWebViewCreationParams params;

  /// Stable id of this view. It is unique inside the app.
  int get viewId => params.id;

  bool _paused = false;

  /// Whether the app explicitly paused this view.
  bool get isPaused => _paused;

  /// Sends a raw command to the platform implementation.
  @protected
  Future<Object?> sendCommand(String method, [Map<String, dynamic>? args]);

  /// Convenience wrapper for commands without a return value.
  @protected
  Future<void> sendVoid(String method, [Map<String, dynamic>? args]) async {
    await sendCommand(method, args);
  }

  /// Marks the controller as ready and notifies `onCreated` once.
  @protected
  void markReady() {
    if (isDisposed || isReady) {
      return;
    }
    _readyCompleter.complete();
    params.callbacks.onCreated?.call(this);
  }

  /// Fails [ready] when the native view could not be created.
  @protected
  void markCreationFailed(Object error) {
    if (isDisposed || isReady) {
      return;
    }
    final description = error.toString();
    _readyCompleter.completeError(error);
    params.callbacks.onError?.call(
      TauriWebViewError(
        code: -1,
        description: description,
        isFatal: true,
      ),
    );
  }

  @protected
  final Completer<void> _readyCompleter = Completer<void>();

  @protected
  final Map<int, Completer<String>> pendingEvaluations =
      <int, Completer<String>>{};

  int _evaluationCounter = 0;

  @protected
  int nextEvaluationId() => ++_evaluationCounter;

  bool _disposed = false;

  Future<void> get ready => _readyCompleter.future;

  bool get isReady => _readyCompleter.isCompleted && !_disposed;

  bool get isDisposed => _disposed;

  /// Loads [url]. [headers] are applied when the platform supports it.
  Future<void> loadUrl(String url, {Map<String, String>? headers}) async {
    await _ensureReady();
    await sendVoid('loadUrl', <String, dynamic>{
      'url': url,
      if (headers != null && headers.isNotEmpty) 'headers': headers,
    });
  }

  /// Loads an HTML string.
  Future<void> loadHtmlString(String html, {String? baseUrl}) async {
    await _ensureReady();
    await sendVoid('loadHtml', <String, dynamic>{
      'html': html,
      'baseUrl': baseUrl,
    });
  }

  Future<void> reload() async {
    await _ensureReady();
    await sendVoid('reload');
  }

  Future<void> goBack() async {
    await _ensureReady();
    await sendVoid('goBack');
  }

  Future<void> goForward() async {
    await _ensureReady();
    await sendVoid('goForward');
  }

  Future<bool> canGoBack() async {
    await _ensureReady();
    final value = await sendCommand('canGoBack');
    return value == true || value == 1;
  }

  Future<bool> canGoForward() async {
    await _ensureReady();
    final value = await sendCommand('canGoForward');
    return value == true || value == 1;
  }

  /// Returns the current URL, when the engine can report it.
  Future<String?> getUrl() async {
    await _ensureReady();
    final value = await sendCommand('getUrl');
    return value?.toString();
  }

  /// Returns the current document title, when the engine can report it.
  Future<String?> getTitle() async {
    await _ensureReady();
    final value = await sendCommand('getTitle');
    return value?.toString();
  }

  /// Evaluates [javascript] and returns the raw result (usually JSON).
  Future<String> evaluateJavascript(String javascript) async {
    await _ensureReady();
    final value = await sendCommand('evaluateJavascript', <String, dynamic>{
      'javascript': javascript,
    });
    return value?.toString() ?? '';
  }

  /// Evaluates [javascript] and decodes the JSON result into a Dart value.
  Future<Object?> runJavaScript(String javascript) async {
    final raw = await evaluateJavascript(javascript);
    if (raw.isEmpty || raw == 'null') {
      return null;
    }
    try {
      return jsonDecode(raw);
    } on FormatException {
      return raw;
    }
  }

  /// Sets the user agent. Pass `null` to restore the engine default.
  Future<void> setUserAgent(String? userAgent) async {
    await _ensureReady();
    await sendVoid('setUserAgent', <String, dynamic>{'userAgent': userAgent});
  }

  /// Enables or disables JavaScript at runtime.
  Future<void> setJavaScriptEnabled(bool enabled) async {
    await _ensureReady();
    await sendVoid(
      'setJavaScriptEnabled',
      <String, dynamic>{'enabled': enabled},
    );
  }

  /// Clears the HTTP cache.
  Future<void> clearCache() async {
    await _ensureReady();
    await sendVoid('clearCache');
  }

  /// Clears cookies and other browsing data.
  Future<void> clearCookies() async {
    await _ensureReady();
    await sendVoid('clearCookies');
  }

  /// Sends [message] to JavaScript as `channel`.
  ///
  /// The page receives it through
  /// `window.tauriWebView.onMessage((channel, message) { ... })`.
  Future<void> postMessage(String channel, String message) async {
    await _ensureReady();
    await sendVoid('postMessage', <String, dynamic>{
      'channel': channel,
      'message': message,
    });
  }

  /// Pauses rendering and lowers the renderer priority.
  ///
  /// This is the main low-memory lever. Call it when the view is covered by a
  /// route, scrolled out of view or the app goes to background.
  Future<void> setPaused(bool paused) async {
    if (paused == _paused || _disposed) {
      return;
    }
    _paused = paused;
    await _ensureReady();
    await sendVoid('setPaused', <String, dynamic>{'paused': paused});
  }

  /// Releases caches and renderer resources without destroying the page.
  Future<void> trimMemory() async {
    if (_disposed) {
      return;
    }
    await _ensureReady();
    await sendVoid('trimMemory');
  }

  /// Destroys the native view and frees its memory.
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    for (final completer in pendingEvaluations.values) {
      if (!completer.isCompleted) {
        completer.completeError(
          StateError('The WebView was disposed before the result arrived.'),
        );
      }
    }
    pendingEvaluations.clear();
    await disposeNative();
  }

  /// Implemented by each platform. Must be idempotent.
  @protected
  Future<void> disposeNative();

  @protected
  Future<void> _ensureReady() async {
    if (_disposed) {
      throw StateError('This TauriWebViewController was already disposed.');
    }
    await ready;
  }

  /// Feeds a native event into the shared callback pipeline.
  ///
  /// Platform implementations call this from their method/event channel.
  void handleEvent(Map<String, dynamic> event) {
    final type = event['type'] as String?;
    final callbacks = params.callbacks;
    switch (type) {
      case 'pageStarted':
        callbacks.onPageStarted?.call(event['url'] as String? ?? '');
      case 'pageFinished':
        callbacks.onPageFinished?.call(event['url'] as String? ?? '');
      case 'progress':
        callbacks.onProgress?.call((event['progress'] as num?)?.toInt() ?? 0);
      case 'titleChanged':
        callbacks.onTitleChanged?.call(event['title'] as String? ?? '');
      case 'urlChanged':
        callbacks.onUrlChanged?.call(event['url'] as String? ?? '');
      case 'consoleMessage':
        callbacks.onConsoleMessage?.call(
          TauriConsoleMessage.fromMap(
            (event['message'] as Map?)?.cast<String, dynamic>() ??
                const <String, dynamic>{},
          ),
        );
      case 'error':
        callbacks.onError?.call(TauriWebViewError.fromMap(event));
      case 'message':
        callbacks.onMessage?.call(
          event['channel'] as String? ?? '',
          event['message'] as String? ?? '',
        );
      case 'navigationRequest':
        final url = event['url'] as String? ?? '';
        final allow = callbacks.onNavigationRequest?.call(url) ?? true;
        if (allow) {
          unawaited(sendVoid('continueNavigation', <String, dynamic>{
            'url': url,
          }));
        }
      case 'evalResult':
        final id = (event['requestId'] as num?)?.toInt();
        final completer = id == null ? null : pendingEvaluations.remove(id);
        if (completer != null && !completer.isCompleted) {
          completer.complete(event['result']?.toString() ?? '');
        }
      case 'renderProcessGone':
        callbacks.onRenderProcessGone?.call(
          event['reason'] as String? ?? 'renderer terminated',
        );
      case 'memoryPressure':
        final level = (event['level'] as num?)?.toInt() ?? 0;
        if (params.settings.memoryMode == TauriWebViewMemoryMode.low &&
            level >= 40) {
          unawaited(trimMemory());
        }
    }
  }
}
