import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_webview_tauri_platform_interface/flutter_webview_tauri_platform_interface.dart';

/// A low-memory WebView widget backed by the operating-system engine.
///
/// * Android: `android.webkit.WebView`
/// * Linux: WebKitGTK through `wry` (the engine used by Tauri)
/// * Windows: WebView2 through `wry`
/// * Web: a same-API `<iframe>` compatibility layer
///
/// The widget does not allocate anything until it is first laid out. Call
/// [TauriWebView.disposeAll] when the app is shutting down.
class TauriWebView extends StatefulWidget {
  const TauriWebView({
    super.key,
    this.initialUrl,
    this.initialHtml,
    this.baseUrl,
    this.initialHeaders = const <String, String>{},
    this.settings = const TauriWebViewSettings(),
    this.paused = false,
    this.onWebViewCreated,
    this.onPageStarted,
    this.onPageFinished,
    this.onProgress,
    this.onTitleChanged,
    this.onUrlChanged,
    this.onConsoleMessage,
    this.onError,
    this.onNavigationRequest,
    this.onMessage,
    this.onRenderProcessGone,
  }) : assert(
          initialUrl == null || initialHtml == null,
          'Pass initialUrl or initialHtml, not both.',
        );

  /// Initial URL. Mutually exclusive with [initialHtml].
  final String? initialUrl;

  /// Initial HTML document. Mutually exclusive with [initialUrl].
  final String? initialHtml;

  /// Base URL used with [initialHtml] (helps relative assets and same-origin
  /// checks on Web).
  final String? baseUrl;

  /// Extra HTTP headers for [initialUrl] (Android and desktop).
  final Map<String, String> initialHeaders;

  /// Creation settings, including the low-memory policy.
  final TauriWebViewSettings settings;

  /// Pauses rendering immediately. When `true` the native view is hidden and
  /// the renderer is downgraded to the lowest priority.
  final bool paused;

  /// Receives the controller as soon as the native view exists.
  final ValueChanged<TauriWebViewController>? onWebViewCreated;

  final ValueChanged<String>? onPageStarted;
  final ValueChanged<String>? onPageFinished;
  final ValueChanged<int>? onProgress;
  final ValueChanged<String>? onTitleChanged;
  final ValueChanged<String>? onUrlChanged;
  final ValueChanged<TauriConsoleMessage>? onConsoleMessage;
  final ValueChanged<TauriWebViewError>? onError;

  /// Called before a navigation. Return `true` to allow it.
  ///
  /// On Web this is best-effort: cross-origin navigations cannot be
  /// intercepted by the iframe compatibility layer.
  final bool Function(String url)? onNavigationRequest;

  /// JavaScript -> Dart messages.
  final void Function(String channel, String message)? onMessage;

  /// Android: the renderer process was killed by the system.
  final ValueChanged<String>? onRenderProcessGone;

  static int _nextId =
      DateTime.now().microsecondsSinceEpoch.remainder(0x3fffffff);

  static int _allocateId() => _nextId++;

  /// Frees engine-level resources. Safe to call multiple times.
  static Future<void> disposeAll() => TauriWebViewPlatform.instance.dispose();

  /// Returns native engine bookkeeping for diagnostics.
  static Future<TauriWebViewMemoryInfo> memoryInfo() =>
      TauriWebViewPlatform.instance.memoryInfo();

  @override
  State<TauriWebView> createState() => _TauriWebViewState();
}

class _TauriWebViewState extends State<TauriWebView>
    with WidgetsBindingObserver {
  final TauriWebViewCallbacks _callbacks = TauriWebViewCallbacks();
  TauriWebViewController? _controller;
  late final int _viewId;
  bool _appPaused = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _viewId = TauriWebView._allocateId();
    _applyCallbacks();
    _createController();
  }

  void _applyCallbacks() {
    _callbacks
      ..onCreated = widget.onWebViewCreated
      ..onPageStarted = widget.onPageStarted
      ..onPageFinished = widget.onPageFinished
      ..onProgress = widget.onProgress
      ..onTitleChanged = widget.onTitleChanged
      ..onUrlChanged = widget.onUrlChanged
      ..onConsoleMessage = widget.onConsoleMessage
      ..onError = widget.onError
      ..onNavigationRequest = widget.onNavigationRequest
      ..onMessage = widget.onMessage
      ..onRenderProcessGone = widget.onRenderProcessGone;
  }

  Future<void> _createController() async {
    try {
      await TauriWebViewPlatform.instance.initialize();
      final settings = widget.settings.copyWith(
        interceptNavigation:
            widget.settings.interceptNavigation ||
            widget.onNavigationRequest != null,
      );
      final controller = await TauriWebViewPlatform.instance.create(
        TauriWebViewCreationParams(
          id: _viewId,
          callbacks: _callbacks,
          initialUrl: widget.initialUrl,
          initialHtml: widget.initialHtml,
          baseUrl: widget.baseUrl,
          initialHeaders: widget.initialHeaders,
          settings: settings,
        ),
      );
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() => _controller = controller);
      await controller.setPaused(widget.paused || _appPaused);
    } on Object catch (error, stack) {
      widget.onError?.call(
        TauriWebViewError(
          code: -1,
          description: 'Failed to create WebView: $error',
          isFatal: true,
        ),
      );
      FlutterError.reportError(
        FlutterErrorDetails(exception: error, stack: stack, library: 'flutter_webview_tauri'),
      );
    }
  }

  @override
  void didUpdateWidget(covariant TauriWebView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _applyCallbacks();
    if (oldWidget.paused != widget.paused) {
      unawaited(_controller?.setPaused(widget.paused || _appPaused));
    }
    if (oldWidget.settings.javaScriptEnabled !=
        widget.settings.javaScriptEnabled) {
      unawaited(
        _controller?.setJavaScriptEnabled(widget.settings.javaScriptEnabled),
      );
    }
    if (oldWidget.settings.userAgent != widget.settings.userAgent) {
      unawaited(_controller?.setUserAgent(widget.settings.userAgent));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Só pausa quando o app sai de cena de verdade (hidden/detached).
    // `inactive` NÃO pode pausar: no desktop Linux (Wayland) o embedder
    // emite inactive na abertura/janela sem foco e o resumed pode nunca
    // chegar — a view ficava escondida para sempre (set_visible(false)
    // no nativo) mesmo carregando a página normalmente: player em branco
    // no Linux/Wayland, funcionando em X11.
    final paused =
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached;
    if (paused == _appPaused) {
      return;
    }
    _appPaused = paused;
    unawaited(_controller?.setPaused(widget.paused || _appPaused));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_controller?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) {
      return const SizedBox.expand();
    }
    return TauriWebViewPlatform.instance.buildView(controller);
  }
}
