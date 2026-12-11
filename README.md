# flutter_webview_tauri

A low-memory Flutter WebView plugin backed by the operating-system WebView engine (the same class of engine used by Tauri/wry), with a Web iframe compatibility layer.

## Why

Most Flutter WebView plugins are fine for one screen. This project targets the case where memory matters:

- **Android**: uses the system `android.webkit.WebView` (no bundled Chromium).
- **Linux**: uses WebKitGTK via `wry` (Tauri's WebView abstraction).
- **Windows**: uses WebView2 via `wry`.
- **Web**: uses an `<iframe>` with the same Dart API (browser-managed memory).

The widget exposes explicit memory controls:

- `TauriWebViewMemoryMode.low` (default): pauses rendering, lowers renderer priority, and trims caches when the view is not visible.
- `paused`: manually suspend a view (useful for offscreen pages/lists/routes).
- `trimMemory()`: release caches without destroying the page.
- automatic pause on app lifecycle changes.

## Packages

This repository is a multi-package workspace:

| Package | Role |
|---|---|
| `packages/flutter_webview_tauri` | App-facing widget/API (`TauriWebView`, controller) |
| `packages/flutter_webview_tauri_platform_interface` | Shared types and platform contract |
| `packages/flutter_webview_tauri_android` | Android implementation (system WebView) |
| `packages/flutter_webview_tauri_desktop` | Linux/Windows implementation (Rust + wry) |
| `packages/flutter_webview_tauri_web` | Web implementation (`<iframe>`) |

## Quick start

```dart
import 'package:flutter/material.dart';
import 'package:flutter_webview_tauri/flutter_webview_tauri.dart';

class Page extends StatefulWidget {
  const Page({super.key});
  @override
  State<Page> createState() => _PageState();
}

class _PageState extends State<Page> {
  TauriWebViewController? controller;

  @override
  Widget build(BuildContext context) {
    return TauriWebView(
      initialUrl: 'https://example.com',
      settings: const TauriWebViewSettings(
        memoryMode: TauriWebViewMemoryMode.low,
      ),
      onWebViewCreated: (c) => controller = c,
      onMessage: (channel, message) {
        debugPrint('js -> dart [$channel] $message');
      },
    );
  }
}
```

## JS bridge

From the page (injected automatically on Android/desktop; same-origin on Web; include manually for cross-origin Web pages):

```js
window.tauriWebView.postMessage('channel', 'hello from JS');
window.tauriWebView.onMessage((channel, message) => {
  console.log(channel, message);
});
```

From Dart:

```dart
await controller.postMessage('channel', 'hello from Dart');
final title = await controller.runJavaScript('document.title');
```

## Desktop build requirements

The desktop implementation builds a small Rust `cdylib` (`wry`).

- Rust toolchain (stable, >= 1.77)
- **Linux**: WebKitGTK development packages (the same ones required by Tauri/wry, e.g. `libwebkit2gtk-4.1-dev`, `libgtk-3-dev`, `libsoup-3.0-dev` depending on distro)
- **Windows**: WebView2 Runtime (Evergreen) + Visual Studio C++ build tools

The Flutter Linux/Windows plugin CMake invokes `cargo build --release` for the native core and bundles the resulting library.

## Limitations / notes

- Web is a compatibility layer: cross-origin iframe pages cannot be inspected, scripted, or have navigation intercepted reliably. Same-origin pages get the bridge injected automatically.
- `setUserAgent` / `setJavaScriptEnabled` after creation are best-effort on desktop (apply at creation time for deterministic behavior).
- Desktop WebViews are native overlays positioned over the Flutter view (not texture-composited). This keeps memory low but means they behave as native overlays.

## Example

See [`packages/flutter_webview_tauri/example`](packages/flutter_webview_tauri/example).

```bash
cd packages/flutter_webview_tauri/example
flutter run -d linux   # or windows / android / chrome
```

## Status

This project is an early scaffold focused on the low-memory architecture. Platform behavior and API may evolve before a stable release.

## Use case (quando usar)

Use este plugin quando você precisa embutir conteúdo web no Flutter, mas quer controlar consumo de memória:

- Muitas telas/listas com WebView (ou WebViews que ficam fora de tela).
- Apps que alternam rotas e não podem deixar WebView renderizando em background.
- Cenários onde você quer pausar (`paused: true`), fazer trim (`trimMemory()`), ou usar modo `low`.

Se você precisa de uma WebView "sempre ativa" e máxima compatibilidade de recursos avançados, use o modo `performance`/ajuste os settings.
