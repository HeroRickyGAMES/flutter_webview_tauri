import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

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

  /// Último frame renderizado pelo WebKit quando `renderMode=snapshot`.
  /// O host desenha esta imagem dentro da árvore do Flutter em vez de
  /// depender da janela nativa sobreposta.
  final ValueNotifier<ui.Image?> frame = ValueNotifier<ui.Image?>(null);

  @override
  void handleEvent(Map<String, dynamic> event) {
    if (event['type'] == 'frame') {
      final width = (event['width'] as num?)?.toInt() ?? 0;
      final height = (event['height'] as num?)?.toInt() ?? 0;
      final data = event['data'];
      if (width <= 0 || height <= 0 || data is! String) {
        return;
      }
      final bytes = base64Decode(data);
      ui.decodeImageFromPixels(
        bytes,
        width,
        height,
        ui.PixelFormat.rgba8888,
        (image) {
          if (isDisposed) {
            image.dispose();
            return;
          }
          final previous = frame.value;
          frame.value = image;
          previous?.dispose();
        },
      );
      return;
    }
    super.handleEvent(event);
  }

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

  /// Repassa um clique; [x] e [y] vão de 0 a 1 dentro do WebView.
  Future<void> click(double x, double y) =>
      sendVoid('click', <String, dynamic>{'x': x, 'y': y});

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
    frame.value?.dispose();
    frame.value = null;
    frame.dispose();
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

  /// No Linux o WebView pode ser espelhado para o Flutter como imagem
  /// (`renderMode=snapshot` no `extra`), em vez de depender da janela nativa
  /// sobreposta — que o GTK esconde atrás da superfície do Flutter quando a
  /// janela ganha foco (issue #104).
  bool get _snapshotMode =>
      defaultTargetPlatform == TargetPlatform.linux &&
      widget.controller.params.settings.extra['renderMode'] == 'snapshot';

  double get _snapshotScale =>
      double.tryParse(
        widget.controller.params.settings.extra['snapshotScale'] ?? '',
      ) ??
      1.0;

  /// `snapshotClicks=true`: o clique na imagem chega à página. Sem isso a
  /// imagem é só visual e o app decide o que fazer com o clique.
  bool get _forwardClicks =>
      _snapshotMode &&
      widget.controller.params.settings.extra['snapshotClicks'] == 'true';

  Future<void> _click(Offset position) async {
    final size = context.size;
    if (size == null || size.isEmpty) return;
    try {
      await widget.controller.click(
        (position.dx / size.width).clamp(0.0, 1.0),
        (position.dy / size.height).clamp(0.0, 1.0),
      );
    } on PlatformException catch (error) {
      debugPrint('flutter_webview_tauri: clique não repassado: $error');
    }
  }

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
    // No modo snapshot o WebView nativo pode renderizar maior do que o
    // espaço exibido: o Flutter reduz a imagem e o vídeo fica mais nítido.
    final scale = _snapshotMode ? _snapshotScale : 1.0;
    final physical = Rect.fromLTWH(
      rect.left * ratio,
      rect.top * ratio,
      rect.width * ratio * scale,
      rect.height * ratio * scale,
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
    final view = _OverlayRectReporter(
      onRect: _onRect,
      child: _snapshotMode
          ? ValueListenableBuilder<ui.Image?>(
              valueListenable: widget.controller.frame,
              builder: (context, image, _) {
                if (image == null) {
                  return const SizedBox.expand();
                }
                return RawImage(
                  image: image,
                  // cover: preserva a proporção do frame; se a caixa diferir
                  // por 1px, corta em vez de esticar (o "desenquadrado").
                  fit: BoxFit.cover,
                  filterQuality: FilterQuality.medium,
                );
              },
            )
          : const SizedBox.expand(),
    );
    if (!_forwardClicks) return view;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) => unawaited(_click(details.localPosition)),
        child: view,
      ),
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
