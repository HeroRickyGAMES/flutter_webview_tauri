import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webview_tauri_platform_interface/flutter_webview_tauri_platform_interface.dart';

void main() {
  group('TauriWebViewSettings', () {
    test('toMap includes low-memory defaults', () {
      const settings = TauriWebViewSettings();
      final map = settings.toMap();

      expect(map['memoryMode'], 'low');
      expect(map['javaScriptEnabled'], isTrue);
      expect(map['cacheEnabled'], isTrue);
      expect(map['interceptNavigation'], isFalse);
      expect(map['backgroundColor'], 0xFFFFFFFF);
    });

    test('copyWith preserves unspecified values', () {
      const settings = TauriWebViewSettings(
        javaScriptEnabled: false,
        memoryMode: TauriWebViewMemoryMode.performance,
        userAgent: 'ua',
      );
      final copy = settings.copyWith(interceptNavigation: true);

      expect(copy.javaScriptEnabled, isFalse);
      expect(copy.memoryMode, TauriWebViewMemoryMode.performance);
      expect(copy.userAgent, 'ua');
      expect(copy.interceptNavigation, isTrue);
    });
  });

  group('TauriWebViewError', () {
    test('fromMap parses fields', () {
      final error = TauriWebViewError.fromMap(const <String, dynamic>{
        'code': 404,
        'description': 'Not found',
        'url': 'https://example.com',
        'isFatal': true,
      });

      expect(error.code, 404);
      expect(error.description, 'Not found');
      expect(error.url, 'https://example.com');
      expect(error.isFatal, isTrue);
    });
  });

  group('TauriConsoleMessage', () {
    test('fromMap parses fields', () {
      final message = TauriConsoleMessage.fromMap(const <String, dynamic>{
        'level': 'warning',
        'message': 'hi',
        'source': 'app.js',
        'line': 12,
      });

      expect(message.level, 'warning');
      expect(message.message, 'hi');
      expect(message.source, 'app.js');
      expect(message.line, 12);
    });
  });
}
