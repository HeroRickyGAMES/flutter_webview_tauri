import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_webview_tauri_platform_interface/flutter_webview_tauri_platform_interface.dart';

/// Android implementation of `flutter_webview_tauri`.
///
/// Each widget gets a real `android.webkit.WebView` inside a Flutter platform
/// view using Surface/Hybrid Composition (no texture copy). The renderer
/// priority is lowered whenever the view is not visible.
class TauriWebViewAndroid extends TauriWebViewPlatform {
  /// Called by the Flutter plugin registrant.
  static void registerWith() {
    TauriWebViewPlatform.instance = TauriWebViewAndroid();
  }

  static const String viewType = 'dev.tauriwebview/webview';
  static const String _channelPrefix = 'dev.tauriwebview/view_';
  static final Set<_AndroidController> _controllers = <_AndroidController>{};

  @override
  Future<TauriWebViewController> create(
    TauriWebViewCreationParams params,
  ) async {
    final controller = _AndroidController(params);
    _controllers.add(controller);
    return controller;
  }

  @override
  Widget buildView(TauriWebViewController controller) {
    return _AndroidWebViewHost(controller as _AndroidController);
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
      engine: 'android-webview',
      liveViews: _controllers.where((c) => !c.isDisposed).length,
      suspendedViews: _controllers.where((c) => c.isPaused).length,
    );
  }
}

class _AndroidController extends TauriWebViewController {
  _AndroidController(super.params)
      : _channel = MethodChannel(
          '${TauriWebViewAndroid._channelPrefix}${params.id}',
        ) {
    _channel.setMethodCallHandler(_handleMethodCall);
  }

  final MethodChannel _channel;

  Future<Object?> _handleMethodCall(MethodCall call) async {
    if (call.method == 'event') {
      final arguments = call.arguments;
      if (arguments is Map) {
        handleEvent(arguments.cast<String, dynamic>());
      }
    }
    return null;
  }

  /// Called when the Android `PlatformView` finished its native setup.
  void onPlatformViewCreated() {
    markReady();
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
    return _channel.invokeMethod<Object?>(method, args);
  }

  @override
  Future<void> disposeNative() async {
    _channel.setMethodCallHandler(null);
    if (isReady) {
      try {
        await _channel.invokeMethod<void>('dispose');
      } on PlatformException {
        // The platform view may already be gone.
      } on MissingPluginException {
        // Engine detached before the view was created.
      }
    }
    TauriWebViewAndroid._controllers.remove(this);
  }
}

class _AndroidWebViewHost extends StatelessWidget {
  const _AndroidWebViewHost(this.controller);

  final _AndroidController controller;

  @override
  Widget build(BuildContext context) {
    return PlatformViewLink(
      viewType: TauriWebViewAndroid.viewType,
      surfaceFactory: (context, platformController) {
        return AndroidViewSurface(
          controller: platformController as AndroidViewController,
          gestureRecognizers:
              const <Factory<OneSequenceGestureRecognizer>>{},
          hitTestBehavior: PlatformViewHitTestBehavior.opaque,
        );
      },
      onCreatePlatformView: (params) {
        final platformController =
            PlatformViewsService.initSurfaceAndroidView(
          id: params.id,
          viewType: TauriWebViewAndroid.viewType,
          layoutDirection: Directionality.of(context),
          creationParams: controller.params.toMap(),
          creationParamsCodec: const StandardMessageCodec(),
          onFocus: () => params.onFocusChanged(true),
        );
        platformController.addOnPlatformViewCreatedListener((_) {
          controller.onPlatformViewCreated();
        });
        platformController.create();
        return platformController;
      },
    );
  }
}
