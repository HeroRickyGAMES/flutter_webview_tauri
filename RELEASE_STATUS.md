# Release / CI status (`flutter_webview_tauri`)

## O que era aquela pipeline

- Workflow: `.github/workflows/ci.yml` (nome: **CI**).
- Gatilho: `push`/`pull_request` para `master`.
- **Não é** workflow de publicação no pub.dev (não existe workflow de publish neste repositório).
- O log colado corresponde à execução do commit `343f8d30039fb6593b5c20d390aa21dd2c397589` (último commit que estava no `master` remoto na época).

## Por que falhou

O job `dart` falhou no passo `Check Rust core` (`cargo check` em `packages/tauri_webview_desktop/native`) com erros de compilação Rust:

- `webview` fora de escopo no `create_view` (variável criada dentro de bloco `#[cfg]` mas usada fora).
- `set_enable_page_cache` indisponível porque `SettingsExt` não estava em escopo (WebKitGTK).
- Aviso/deprecação de `set_web_process_count_limit` (tratado).

## Correções aplicadas localmente (não commitadas)

- `packages/tauri_webview_desktop/native/src/lib.rs`: corrige escopo de `webview` no `create_view`; importa `SettingsExt`; marca `set_web_process_count_limit` como `#[allow(deprecated)]`.
- `.github/workflows/ci.yml`: ajusta `working-directory` para os diretórios reais (`packages/tauri_webview_*`).
- `pubspec_overrides.yaml` (pacotes/exemplo): ajusta paths para os diretórios reais (`../tauri_webview_*`), corrigindo fallout do rename.
- Adicionados `LICENSE` e `README.md` nos pacotes publicáveis (`platform_interface`, `android`, `desktop`, `web`) para atender requisitos do pub.dev.

## Validação local executada

- `flutter test` em `packages/tauri_webview_platform_interface`: **OK** (4 testes).
- `flutter analyze` em `packages/tauri_webview_web`: **OK**.
- `flutter analyze` em `packages/tauri_webview_android`: **OK**.
- `flutter analyze` em `packages/tauri_webview`: **OK**.
- `cargo check` do core desktop: **não validado localmente** neste ambiente (Rust/Cargo local é 1.75.0, antigo para algumas dependências; CI usa Rust stable). Os erros de compilação reportados pelo CI foram corrigidos no código.

## Pendências para publicar no pub.dev

1. Revisar o rename para `flutter_webview_tauri` (nomes de pacote/imports/metadata já ajustados; confirmar se a API Dart pública deve manter `TauriWebView`/`TauriWebViewController` ou ser renomeada).
2. Confirmar metadados de publicação em cada `pubspec.yaml` (description/homepage/repository/issue_tracker/version) e que não há `publish_to: none` nos pacotes a publicar.
3. Rodar CI no GitHub após commit/push e confirmar que está verde.
4. Publicar em ordem de dependência (dry-run antes):
   1. `flutter_webview_tauri_platform_interface`
   2. `flutter_webview_tauri_android` / `flutter_webview_tauri_desktop` / `flutter_webview_tauri_web`
   3. `flutter_webview_tauri`
5. Comando: `dart pub publish --dry-run` em cada pacote, depois `dart pub publish` (requer confirmação/conta pub.dev).

## Observação

Há alterações locais não commitadas (rename + correções). O remoto `master` ainda está no commit `343f8d3` até novo push.
