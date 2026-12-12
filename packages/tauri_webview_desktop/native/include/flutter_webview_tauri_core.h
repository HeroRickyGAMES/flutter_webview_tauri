#ifndef TAURI_WEBVIEW_CORE_H_
#define TAURI_WEBVIEW_CORE_H_

#include <stdint.h>

#if defined(_WIN32)
#define TAURI_WEBVIEW_EXPORT __declspec(dllimport)
#else
#define TAURI_WEBVIEW_EXPORT __attribute__((visibility("default")))
#endif

#if defined(__cplusplus)
extern "C" {
#endif

/// Called by the native side for every event produced by a WebView.
///
/// `event_json` is a NUL terminated UTF-8 JSON object and is only valid for the
/// duration of the call. `user_data` is the pointer passed to
/// `flutter_webview_tauri_core_create`.
typedef void (*TauriWebViewEventCallback)(int64_t id,
                                          const char* event_json,
                                          void* user_data);

/// Creates a WebView.
///
/// Linux: `parent` must be a `GtkFixed*`.
/// Windows: `parent` must be a `HWND` cast to `void*`.
///
/// Returns 0 on success and -1 on failure. Use
/// `flutter_webview_tauri_core_last_error` to read the error message.
TAURI_WEBVIEW_EXPORT int32_t flutter_webview_tauri_core_create(
    int64_t id,
    void* parent,
    double x,
    double y,
    double width,
    double height,
    const char* options_json,
    TauriWebViewEventCallback callback,
    void* user_data);

/// Moves and resizes the native overlay. Coordinates are physical pixels.
TAURI_WEBVIEW_EXPORT int32_t flutter_webview_tauri_core_set_bounds(int64_t id,
                                                           double x,
                                                           double y,
                                                           double width,
                                                           double height,
                                                           int32_t visible);

/// Runs a command such as `loadUrl`, `reload` or `evaluateJavascript`.
///
/// Returns 0 on success and -1 on failure.
TAURI_WEBVIEW_EXPORT int32_t flutter_webview_tauri_core_command(int64_t id,
                                                         const char* method,
                                                         const char* args_json);

/// Returns the current URL. Free the result with
/// `flutter_webview_tauri_core_free_string`. Returns NULL when unavailable.
TAURI_WEBVIEW_EXPORT char* flutter_webview_tauri_core_get_url(int64_t id);

/// Returns the last known document title. Free with
/// `flutter_webview_tauri_core_free_string`.
TAURI_WEBVIEW_EXPORT char* flutter_webview_tauri_core_get_title(int64_t id);

TAURI_WEBVIEW_EXPORT int32_t flutter_webview_tauri_core_can_go_back(int64_t id);
TAURI_WEBVIEW_EXPORT int32_t flutter_webview_tauri_core_can_go_forward(int64_t id);

/// Returns the last error emitted by this thread. Do not free.
TAURI_WEBVIEW_EXPORT const char* flutter_webview_tauri_core_last_error(void);

/// Destroys one WebView. Safe to call with an unknown id.
TAURI_WEBVIEW_EXPORT void flutter_webview_tauri_core_destroy(int64_t id);

/// Destroys every WebView. Safe to call multiple times.
TAURI_WEBVIEW_EXPORT void flutter_webview_tauri_core_destroy_all(void);

/// Frees a string returned by this library.
TAURI_WEBVIEW_EXPORT void flutter_webview_tauri_core_free_string(char* value);

#if defined(__cplusplus)
}
#endif

#endif  // TAURI_WEBVIEW_CORE_H_
