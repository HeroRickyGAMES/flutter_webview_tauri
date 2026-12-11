import 'package:flutter/widgets.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'controller.dart';
import 'models.dart';

/// The interface every platform implementation must implement.
abstract class TauriWebViewPlatform extends PlatformInterface {
  TauriWebViewPlatform() : super(token: _token);

  static final Object _token = Object();

  static TauriWebViewPlatform _instance = _UnimplementedPlatform();

  /// The active implementation.
  ///
  /// Flutter calls the generated `registerWith` of the default package for the
  /// current platform. Advanced users can replace it manually.
  static TauriWebViewPlatform get instance => _instance;

  static set instance(TauriWebViewPlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  /// Called once before the first WebView is created.
  Future<void> initialize() async {}

  /// Creates the controller. The native view itself is built lazily by
  /// [buildView], which allows the widget to be measured before allocating it.
  Future<TauriWebViewController> create(TauriWebViewCreationParams params);

  /// Builds the Flutter side of the WebView.
  Widget buildView(TauriWebViewController controller);

  /// Frees engine-level resources. Individual controllers are disposed by their
  /// widgets.
  Future<void> dispose() async {}

  /// Returns implementation bookkeeping for diagnostics.
  Future<TauriWebViewMemoryInfo> memoryInfo() async =>
      TauriWebViewMemoryInfo.unknown;
}

class _UnimplementedPlatform extends TauriWebViewPlatform {
  @override
  Future<TauriWebViewController> create(
    TauriWebViewCreationParams params,
  ) {
    throw UnsupportedError(
      'No flutter_webview_tauri implementation was registered for this platform. '
      'Make sure the app depends on flutter_webview_tauri (which pulls the default '
      'packages) and that the platform is Android, Linux, Windows or Web.',
    );
  }

  @override
  Widget buildView(TauriWebViewController controller) {
    throw UnsupportedError(
      'No flutter_webview_tauri implementation was registered for this platform.',
    );
  }
}
