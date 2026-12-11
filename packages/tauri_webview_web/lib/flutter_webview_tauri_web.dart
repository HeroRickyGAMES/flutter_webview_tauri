import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';
import 'package:flutter_webview_tauri_platform_interface/flutter_webview_tauri_platform_interface.dart';
import 'package:web/web.dart' as web;

/// Web implementation of `flutter_webview_tauri`.
///
/// It keeps the same Dart API as the native implementations but uses an
/// `<iframe>`. The browser owns the process, so memory is managed by the
/// browser tab. The iframe is removed when the controller is disposed.
class TauriWebViewWeb extends TauriWebViewPlatform {
  /// Called by the Flutter web plugin registrant.
  ///
  /// O registrant gerado pelo Flutter 3.50 chama `registerWith(Registrar)`.
  /// A assinatura sem parametro quebrava o build web com
  /// "Too many positional arguments: 0 allowed, but 1 found".
  static void registerWith(Registrar registrar) {
    TauriWebViewPlatform.instance = TauriWebViewWeb();
  }

  static final Set<_WebController> _controllers = <_WebController>{};
  static int _counter = 0;

  @override
  Future<TauriWebViewController> create(
    TauriWebViewCreationParams params,
  ) async {
    final viewType = 'flutter_webview_tauri_iframe_${params.id}_${_counter++}';
    final iframe = web.HTMLIFrameElement();
    iframe.style
      ..setProperty('border', 'none')
      ..setProperty('width', '100%')
      ..setProperty('height', '100%')
      ..setProperty('background', 'transparent');
    iframe.setAttribute('loading', 'lazy');
    final settings = params.settings;
    if (settings.webAllow != null && settings.webAllow!.isNotEmpty) {
      iframe.setAttribute('allow', settings.webAllow!);
    }
    if (settings.webReferrerPolicy != null &&
        settings.webReferrerPolicy!.isNotEmpty) {
      iframe.setAttribute('referrerpolicy', settings.webReferrerPolicy!);
    }
    if (settings.webSandbox.isNotEmpty) {
      iframe.setAttribute('sandbox', settings.webSandbox.join(' '));
    }
    ui_web.platformViewRegistry.registerViewFactory(
      viewType,
      (int viewId) => iframe,
    );
    final controller = _WebController(params, viewType, iframe);
    _controllers.add(controller);
    controller.start();
    return controller;
  }

  @override
  Widget buildView(TauriWebViewController controller) {
    final webController = controller as _WebController;
    return HtmlElementView(viewType: webController.viewType);
  }

  @override
  Future<void> dispose() async {
    final copy = _controllers.toList(growable: false);
    _controllers.clear();
    for (final controller in copy) {
      await controller.dispose();
    }
  }

  @override
  Future<TauriWebViewMemoryInfo> memoryInfo() async {
    return TauriWebViewMemoryInfo(
      engine: 'iframe',
      liveViews: _controllers.where((c) => !c.isDisposed).length,
      suspendedViews: _controllers.where((c) => c.isPaused).length,
    );
  }
}

class _WebController extends TauriWebViewController {
  _WebController(super.params, this.viewType, this.iframe);

  final String viewType;
  final web.HTMLIFrameElement iframe;

  JSFunction? _messageListener;
  bool _started = false;
  bool _sameOrigin = false;

  void start() {
    if (_started) {
      return;
    }
    _started = true;
    _messageListener = ((web.Event event) => _onWindowMessage(event)).toJS;
    web.window.addEventListener('message', _messageListener);
    iframe.addEventListener(
      'load',
      ((web.Event event) {
        _sameOrigin = _canAccessContent();
        _injectBridge();
        final url = _currentUrl() ?? '';
        handleEvent(<String, dynamic>{'type': 'pageFinished', 'url': url});
        final title = _documentTitle();
        if (title != null) {
          handleEvent(<String, dynamic>{'type': 'titleChanged', 'title': title});
        }
      }).toJS,
    );
    if (params.initialHtml != null) {
      final htmlText = params.initialHtml!;
      final base = params.baseUrl;
      iframe.srcdoc = (base == null ? htmlText : _withBase(base, htmlText)).toJS;
      handleEvent(<String, dynamic>{
        'type': 'pageStarted',
        'url': params.baseUrl ?? 'about:srcdoc',
      });
    } else {
      final url = params.initialUrl ?? 'about:blank';
      iframe.src = url;
      handleEvent(<String, dynamic>{'type': 'pageStarted', 'url': url});
    }
    markReady();
  }

  static String _withBase(String base, String document) {
    if (document.contains('<base ')) {
      return document;
    }
    final tag =
        '<base href="${const HtmlEscape(HtmlEscapeMode.attribute).convert(base)}">';
    if (document.contains('<head>')) {
      return document.replaceFirst('<head>', '<head>$tag');
    }
    return '$tag$document';
  }

  bool _canAccessContent() {
    try {
      return iframe.contentDocument != null;
    } on Object {
      return false;
    }
  }

  String? _currentUrl() {
    if (_sameOrigin) {
      try {
        return iframe.contentWindow?.location.href;
      } on Object {
        // Fall through to the iframe attribute.
      }
    }
    return iframe.src;
  }

  String? _documentTitle() {
    if (!_sameOrigin) {
      return null;
    }
    try {
      final title = iframe.contentDocument?.title;
      return title == null || title.isEmpty ? null : title;
    } on Object {
      return null;
    }
  }

  void _injectBridge() {
    if (!_sameOrigin) {
      return;
    }
    try {
      final document = iframe.contentDocument;
      if (document == null) {
        return;
      }
      if (document.getElementById('tauri-webview-bridge') != null) {
        return;
      }
      final script = web.HTMLScriptElement()
        ..id = 'tauri-webview-bridge'
        ..text = webBridgeScript;
      document.documentElement?.append(script);
    } on Object {
      // Cross-origin or blocked by CSP: the page can still include the bridge
      // manually.
    }
  }

  void _onWindowMessage(web.Event event) {
    final message = event as web.MessageEvent;
    final source = message.source;
    if (source != null && source != iframe.contentWindow) {
      return;
    }
    final data = _decodeMessage(message.data);
    if (data == null) {
      return;
    }
    if (data['__flutter_webview_tauri__'] == true) {
      handleEvent(<String, dynamic>{
        'type': 'message',
        'channel': data['channel']?.toString() ?? '',
        'message': data['message']?.toString() ?? '',
      });
      return;
    }
    if (data['__flutter_webview_tauri_console__'] == true) {
      handleEvent(<String, dynamic>{
        'type': 'consoleMessage',
        'message': <String, dynamic>{
          'level': data['level']?.toString() ?? 'log',
          'message': data['message']?.toString() ?? '',
          'source': 'iframe',
        },
      });
      return;
    }
    if (data['__flutter_webview_tauri_nav__'] == true) {
      handleEvent(<String, dynamic>{
        'type': 'navigationRequest',
        'url': data['url']?.toString() ?? '',
      });
    }
  }

  Map<String, dynamic>? _decodeMessage(JSAny? data) {
    if (data == null) {
      return null;
    }
    final dartData = data.dartify();
    if (dartData is String) {
      try {
        final decoded = jsonDecode(dartData);
        if (decoded is Map) {
          return decoded.cast<String, dynamic>();
        }
      } on FormatException {
        return null;
      }
    }
    if (dartData is Map) {
      return dartData.cast<String, dynamic>();
    }
    return null;
  }

  @override
  Future<Object?> sendCommand(
    String method, [
    Map<String, dynamic>? args,
  ]) async {
    switch (method) {
      case 'loadUrl':
        final url = args?['url']?.toString() ?? 'about:blank';
        handleEvent(<String, dynamic>{'type': 'pageStarted', 'url': url});
        iframe.src = url;
        return null;
      case 'loadHtml':
        final document = args?['html']?.toString() ?? '';
        final base = args?['baseUrl']?.toString();
        iframe.srcdoc = (base == null ? document : _withBase(base, document)).toJS;
        return null;
      case 'reload':
        if (_sameOrigin) {
          try {
            iframe.contentWindow?.location.reload();
            return null;
          } on Object {
            // Fall back to re-assigning src.
          }
        }
        iframe.src = iframe.src;
        return null;
      case 'goBack':
        if (_sameOrigin) {
          iframe.contentWindow?.history.back();
          return null;
        }
        throw UnsupportedError(
          'iframe history navigation is not available for cross-origin pages.',
        );
      case 'goForward':
        if (_sameOrigin) {
          iframe.contentWindow?.history.forward();
          return null;
        }
        throw UnsupportedError(
          'iframe history navigation is not available for cross-origin pages.',
        );
      case 'canGoBack':
      case 'canGoForward':
        return false;
      case 'getUrl':
        return _currentUrl();
      case 'getTitle':
        return _documentTitle();
      case 'evaluateJavascript':
        final javascript = args?['javascript']?.toString() ?? '';
        return _evaluate(javascript);
      case 'setUserAgent':
        debugPrint(
          'flutter_webview_tauri: setUserAgent is not supported by the Web iframe '
          'implementation.',
        );
        return null;
      case 'setJavaScriptEnabled':
        debugPrint(
          'flutter_webview_tauri: setJavaScriptEnabled requires recreating the iframe '
          'on Web.',
        );
        return null;
      case 'clearCache':
      case 'clearCookies':
        _clearCookies();
        return null;
      case 'trimMemory':
        // The browser does not expose a per-iframe cache trim. Hiding the
        // iframe lets the tab throttle it.
        if (isPaused) {
          iframe.style.setProperty('visibility', 'hidden');
        }
        return null;
      case 'setPaused':
        final paused = args?['paused'] as bool? ?? false;
        iframe.style.setProperty('visibility', paused ? 'hidden' : 'visible');
        return null;
      case 'postMessage':
        final channel = args?['channel']?.toString() ?? '';
        final message = args?['message']?.toString() ?? '';
        iframe.contentWindow?.postMessage(
          jsonEncode(<String, dynamic>{
            '__flutter_webview_tauri_host__': true,
            'channel': channel,
            'message': message,
          }).toJS,
          '*'.toJS,
        );
        return null;
      case 'continueNavigation':
        final url = args?['url']?.toString();
        if (url != null && url.isNotEmpty) {
          handleEvent(<String, dynamic>{'type': 'pageStarted', 'url': url});
          iframe.src = url;
        }
        return null;
      default:
        throw UnsupportedError('Unknown command "$method" on Web.');
    }
  }

  String _evaluate(String javascript) {
    if (!_sameOrigin) {
      throw UnsupportedError(
        'evaluateJavascript is only available for same-origin iframes on Web.',
      );
    }
    try {
      final window = iframe.contentWindow;
      if (window == null) {
        throw StateError('The iframe has no contentWindow.');
      }
      final result = (window as JSObject).callMethod<JSAny?>(
        'eval'.toJS,
        javascript.toJS,
      );
      final value = result?.dartify();
      try {
        return jsonEncode(value);
      } on Object {
        return jsonEncode(value?.toString());
      }
    } on Object catch (error) {
      throw UnsupportedError('Cannot evaluate JavaScript in the iframe: $error');
    }
  }

  void _clearCookies() {
    if (!_sameOrigin) {
      return;
    }
    try {
      final document = iframe.contentDocument;
      if (document == null) {
        return;
      }
      for (final cookie in document.cookie.split(';')) {
        final name = cookie.split('=').first.trim();
        if (name.isEmpty) {
          continue;
        }
        document.cookie = '$name=; Max-Age=0; path=/';
      }
    } on Object {
      // Cross-origin: cookies are owned by the browser.
    }
  }

  @override
  Future<void> disposeNative() async {
    final listener = _messageListener;
    if (listener != null) {
      web.window.removeEventListener('message', listener);
      _messageListener = null;
    }
    try {
      iframe.src = 'about:blank';
      iframe.remove();
    } on Object {
      // The framework may already have detached the element.
    }
    TauriWebViewWeb._controllers.remove(this);
  }
}

/// Add this script to pages hosted in the iframe when you need the full
/// JavaScript bridge (messages, console forwarding and link interception).
///
/// Same-origin pages get it injected automatically. Cross-origin pages must
/// include it themselves.
const String webBridgeScript = r'''
(function () {
  if (window.tauriWebView) { return; }
  var listeners = [];
  window.tauriWebView = {
    postMessage: function (channel, message) {
      parent.postMessage(JSON.stringify({
        __flutter_webview_tauri__: true,
        channel: channel,
        message: message
      }), '*');
    },
    onMessage: function (handler) {
      listeners.push(handler);
    }
  };
  window.addEventListener('message', function (event) {
    var data = event.data;
    if (typeof data === 'string') {
      try { data = JSON.parse(data); } catch (e) { return; }
    }
    if (data && data.__flutter_webview_tauri_host__ === true) {
      for (var i = 0; i < listeners.length; i++) {
        try { listeners[i](data.channel, data.message); } catch (e) {}
      }
    }
  });
  ['log', 'info', 'warn', 'error'].forEach(function (level) {
    var original = console[level];
    console[level] = function () {
      try {
        parent.postMessage(JSON.stringify({
          __flutter_webview_tauri_console__: true,
          level: level,
          message: Array.prototype.map.call(arguments, String).join(' ')
        }), '*');
      } catch (e) {}
      return original.apply(console, arguments);
    };
  });
  document.addEventListener('click', function (event) {
    var target = event.target;
    var link = target && target.closest ? target.closest('a[href]') : null;
    if (!link) { return; }
    var href = link.href;
    if (!href || href.indexOf('javascript:') === 0) { return; }
    event.preventDefault();
    parent.postMessage(JSON.stringify({
      __flutter_webview_tauri_nav__: true,
      url: href
    }), '*');
  }, true);
})();
''';
