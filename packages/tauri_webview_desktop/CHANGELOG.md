## 0.1.2

- Corrige os nomes dos arquivos-fonte no `CMakeLists.txt` de Linux e Windows,
  que ainda referenciavam os nomes antigos (`flutter_webview_tauri_desktop_*`)
  e quebravam o build nativo com "Cannot find source file".
- Corrige os `#include` internos do Windows para apontar para
  `tauri_webview_desktop_plugin.h`, o nome real no pacote.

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
