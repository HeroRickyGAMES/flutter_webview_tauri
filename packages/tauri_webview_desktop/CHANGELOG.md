## 0.1.9

- Linux: `snapshotClicks=true` no `extra` repassa para a pagina o clique dado
  na imagem do modo snapshot, na mesma posicao.
- Linux e Windows: `newWindow=message` no `extra` envia os links que abririam
  outra janela (`target="_blank"`) para `onMessage`, no canal
  `tauriwebview:newWindow`, com a URL como mensagem. A pagina nao consegue
  escrever nos canais `tauriwebview:*`.
- Linux: numeros decimais nos comandos usam sempre ponto. Em sistemas em
  portugues eles saiam com virgula e o comando perdia os argumentos.

## 0.1.8

- Linux (Wayland/X11): o WebView agora e desenhado dentro do Flutter como
  imagem (`renderMode=snapshot` no `extra`), em vez de depender da janela
  nativa sobreposta. O GTK levanta a superficie do Flutter acima do
  `GtkFixed` quando a janela ganha foco, escondendo o player mesmo com ele
  mapeado e pintando. O WebView continua rodando atras e seus frames sao
  enviados ao Dart por evento; a janela nativa fica transparente e sempre
  visivel para o WebKit nao parar de renderizar. Resolve o player vazio no
  Linux e funciona igual em Wayland e X11.
- `snapshotScale`/`snapshotFps` no `extra` permitem renderizar o WebView em
  resolucao maior que a exibida (video mais nitido) e controlar o custo.
- `apply_visibility` nao esconde mais o WebView no modo snapshot (esconder
  interrompia a renderizacao e os frames paravam).

## 0.1.7

- Corrige o app inteiro ficar sem cliques do mouse no Linux depois de reusar
  o `GtkOverlay` do runner: o `GtkFixed` adicionado como filho de overlay
  ganha uma `GdkWindow` de entrada que cobre o `FlView` e intercepta todos os
  eventos. O filho agora e marcado com
  `gtk_overlay_set_overlay_pass_through(..., TRUE)`. Cliques fora do WebView
  voltam ao Flutter e o WebView continua recebendo os seus pela propria
  subjanela.

## 0.1.6

- Corrige o uso de memoria liberada no registro do plugin no Linux: o canal
  de metodos nao segurava referencia do plugin, entao o `g_object_unref` do
  registro finalizava o objeto. O metodo `create` passava a ler memoria
  liberada e falhava com `The GTK overlay is not available.` (ou seguia com
  lixo e abortava no core Rust). O handler agora usa
  `g_object_ref`/`g_object_unref`, como nos plugins oficiais do Flutter.
- Corrige a janela preta no Linux quando o runner ja cria um `GtkOverlay`:
  o plugin reusa o overlay existente em vez de reparentar o `FlView` ja
  realizado. Reparentar destruia a `GdkWindow`/superficie GL e o primeiro
  frame do Flutter falhava (`Could not determine GL version` /
  `Failed to create platform view rendering surface`).
- Inicializa o GTK via `gtk::init()` no core Rust antes de criar o
  `WebContext` do wry. O runner do Flutter inicializa o GTK pela API C, entao
  o gtk-rs achava que o GTK nao estava inicializado e abortava com
  `GTK has not been initialized. Call gtk::init first.`

## 0.1.5

- Corrige o build Windows com warnings tratados como erro (`/WX`):
  - `C4456`: renomeia a variavel `integer` do ramo `int64_t` em
    `AppendJsonValue`, que ocultava a do ramo `int32_t`.
  - `C2248`: torna publico o construtor de `TauriWebviewDesktopPlugin`, usado
    por `std::make_unique` em `RegisterWithRegistrar`.

## 0.1.4

- Renomeia o header publico do core Rust para `flutter_webview_tauri_core.h`,
  que e o nome incluido pelos fontes C++/C de Linux e Windows. Corrige o
  `fatal error: 'flutter_webview_tauri_core.h' file not found` nos builds
  nativos.

## 0.1.3

- Build nativo mais robusto:
  - O core Rust/wry agora e compilado em `${CMAKE_BINARY_DIR}/rust_core`, fora do
    diretorio do pacote, e declarado como `BYPRODUCTS` do target customizado.
    Isso corrige o `ninja: error ... missing and no known rule to make it` no
    Linux e evita estourar `MAX_PATH` no link do Windows (erro `LNK1104` ao
    abrir o `.natvis` gerado pelo rustc).
  - `RUST_CORE_DIR` e canonicalizado com `REALPATH` antes de chamar o Cargo.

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
