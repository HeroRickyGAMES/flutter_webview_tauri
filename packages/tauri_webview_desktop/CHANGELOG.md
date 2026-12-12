## 0.1.1

- Corrige o build do plugin desktop:
  - Linux: adiciona o header publico do plugin
    (`flutter_webview_tauri_desktop_plugin.h`), que o registrant gerado pelo
    Flutter inclui, e move as funcoes GObject para fora do namespace anonimo.
  - Windows: corrige os caminhos do header C API no `CMakeLists.txt` e no
    `tauri_webview_desktop_plugin_c_api.cpp` (o arquivo esta em
    `include/tauri_webview_desktop/`).
- Requer Rust 1.77+ (o core wry e compilado pelo Cargo no build nativo).

## 0.1.0

- Initial release.
