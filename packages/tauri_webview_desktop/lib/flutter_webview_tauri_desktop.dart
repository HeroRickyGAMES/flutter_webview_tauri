import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_webview_tauri_platform_interface/flutter_webview_tauri_platform_interface.dart';

/// Linux and Windows implementation of `flutter_webview_tauri`.
///
/// The native side is a small C++ plugin that links the Rust `wry` core (the
/// same WebView abstraction used by Tauri). Each Flutter widget is mirrored by
/// a native child WebView positioned on top of the Flutter view. The widget
/// reports its rectangle every frame it paints, so scrolling and resizing stay
/// in sync.
class TauriWebViewDesktop extends TauriWebViewPlatform {
  /// Called by the Flutter plugin registrant.
  static void registerWith() {
    TauriWebViewPlatform.instance = TauriWebViewDesktop();
  }

  static const MethodChannel _channel =
      MethodChannel('dev.tauriwebview/desktop');
  static final Map<int, _DesktopController> _controllers =
      <int, _DesktopController>{};
  static bool _initialized = false;

  @override
  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    _channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'event') {
        final arguments = call.arguments;
        if (arguments is! Map) {
          return null;
        }
        final map = arguments.cast<String, dynamic>();
        final id = (map['id'] as num?)?.toInt();
        final payload = map['payload'];
        if (id == null || payload is! String) {
          return null;
        }
        try {
          final event = jsonDecode(payload);
          if (event is Map) {
            _controllers[id]?.handleEvent(event.cast<String, dynamic>());
          }
        } on FormatException {
          // Ignore malformed native payloads.
        }
      }
      return null;
    });
  }

  @override
  Future<TauriWebViewController> create(
    TauriWebViewCreationParams params,
  ) async {
    await initialize();
    final controller = _DesktopController(params);
    _controllers[params.id] = controller;
    return controller;
  }

  @override
  Widget buildView(TauriWebViewController controller) {
    return _DesktopWebViewHost(controller as _DesktopController);
  }

  @override
  Future<void> dispose() async {
    _controllers.clear();
    try {
      await _channel.invokeMethod<void>('disposeAll');
    } on MissingPluginException {
      // Native plugin not loaded (for example in a widget test).
    } on PlatformException {
      // Engine already shut down.
    }
  }

  @override
  Future<TauriWebViewMemoryInfo> memoryInfo() async {
    return TauriWebViewMemoryInfo(
      engine: defaultTargetPlatform == TargetPlatform.windows
          ? 'webview2 (wry)'
          : 'webkitgtk (wry)',
      liveViews: _controllers.values.where((c) => !c.isDisposed).length,
      suspendedViews: _controllers.values.where((c) => c.isPaused).length,
    );
  }
}

class _DesktopController extends TauriWebViewController {
  _DesktopController(super.params);

  bool _attached = false;
  Rect? _lastRect;
  bool? _lastVisible;

  @override
  Future<Object?> sendCommand(
    String method, [
    Map<String, dynamic>? args,
  ]) async {
    await ready;
    if (isDisposed) {
      return null;
    }
    return TauriWebViewDesktop._channel.invokeMethod<Object?>(
      method,
      <String, dynamic>{'id': viewId, ...?args},
    );
  }

  @override
  Future<String> evaluateJavascript(String javascript) async {
    await ready;
    final requestId = nextEvaluationId();
    final completer = Completer<String>();
    pendingEvaluations[requestId] = completer;
    try {
      await sendVoid('evaluateJavascript', <String, dynamic>{
        'javascript': javascript,
        'requestId': requestId,
      });
    } on Object {
      pendingEvaluations.remove(requestId);
      rethrow;
    }
    return completer.future;
  }

  /// Creates or moves the native overlay.
  void updateOverlay(Rect physicalRect, bool visible) {
    if (isDisposed) {
      return;
    }
    if (!_attached) {
      unawaited(_create(physicalRect, visible));
      return;
    }
    if (_lastRect == physicalRect && _lastVisible == visible) {
      return;
    }
    _lastRect = physicalRect;
    _lastVisible = visible;
    unawaited(
      TauriWebViewDesktop._channel.invokeMethod<void>(
        'updateBounds',
        <String, dynamic>{
          'id': viewId,
          'x': physicalRect.left,
          'y': physicalRect.top,
          'w': physicalRect.width,
          'h': physicalRect.height,
          'visible': visible,
        },
      ),
    );
  }

  Future<void> _create(Rect rect, bool visible) async {
    _attached = true;
    _lastRect = rect;
    _lastVisible = visible;
    try {
      await TauriWebViewDesktop._channel.invokeMethod<void>(
        'create',
        <String, dynamic>{
          'id': viewId,
          'x': rect.left,
          'y': rect.top,
          'w': rect.width,
          'h': rect.height,
          'visible': visible,
          'options': jsonEncode(params.toMap()),
        },
      );
      if (isDisposed) {
        await TauriWebViewDesktop._channel.invokeMethod<void>(
          'dispose',
          <String, dynamic>{'id': viewId},
        );
        return;
      }
      markReady();
    } on Object catch (error) {
      markCreationFailed(error);
    }
  }

  @override
  Future<void> disposeNative() async {
    if (_attached) {
      try {
        await TauriWebViewDesktop._channel.invokeMethod<void>(
          'dispose',
          <String, dynamic>{'id': viewId},
        );
      } on MissingPluginException {
        // Nothing to release.
      } on PlatformException {
        // Already released by the native side.
      }
    }
    TauriWebViewDesktop._controllers.remove(viewId);
  }
}

class _DesktopWebViewHost extends StatefulWidget {
  const _DesktopWebViewHost(this.controller);

  final _DesktopController controller;

  @override
  State<_DesktopWebViewHost> createState() => _DesktopWebViewHostState();
}

class _DesktopWebViewHostState extends State<_DesktopWebViewHost>
    with WidgetsBindingObserver {
  Rect? _logicalRect;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _report();
  }

  @override
  void didChangeMetrics() {
    _report();
  }

  void _onRect(Rect rect) {
    if (_logicalRect == rect) {
      return;
    }
    _logicalRect = rect;
    _report();
  }

  void _report() {
    final rect = _logicalRect;
    if (rect == null || !mounted) {
      return;
    }
    final media = MediaQuery.maybeOf(context);
    final ratio = media?.devicePixelRatio ?? 1.0;
    final physical = Rect.fromLTWH(
      rect.left * ratio,
      rect.top * ratio,
      rect.width * ratio,
      rect.height * ratio,
    );
    final screen = Offset.zero & (media?.size ?? Size.zero);
    final visible = TickerMode.of(context) &&
        rect.overlaps(screen) &&
        rect.width > 0 &&
        rect.height > 0;
    widget.controller.updateOverlay(physical, visible);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _OverlayRectReporter(
      onRect: _onRect,
      child: const SizedBox.expand(),
    );
  }
}

class _OverlayRectReporter extends SingleChildRenderObjectWidget {
  const _OverlayRectReporter({
    required this.onRect,
    required super.child,
  });

  final ValueChanged<Rect> onRect;

  @override
  _RenderOverlayRectReporter createRenderObject(BuildContext context) {
    return _RenderOverlayRectReporter(onRect);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderOverlayRectReporter renderObject,
  ) {
    renderObject.onRect = onRect;
  }
}

class _RenderOverlayRectReporter extends RenderProxyBox {
  _RenderOverlayRectReporter(this.onRect);

  ValueChanged<Rect> onRect;
  bool _scheduled = false;

  @override
  void performLayout() {
    super.performLayout();
    _schedule();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    _schedule();
  }

  void _schedule() {
    if (_scheduled || !attached) {
      return;
    }
    _scheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!attached) {
        return;
      }
      onRect(localToGlobal(Offset.zero) & size);
    });
  }
}
