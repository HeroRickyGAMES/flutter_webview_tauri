#ifndef FLUTTER_PLUGIN_TAURI_WEBVIEW_DESKTOP_PLUGIN_H_
#define FLUTTER_PLUGIN_TAURI_WEBVIEW_DESKTOP_PLUGIN_H_

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <memory>

namespace flutter_webview_tauri_desktop {

class TauriWebviewDesktopPlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(
      flutter::PluginRegistrarWindows* registrar);

  TauriWebviewDesktopPlugin(const TauriWebviewDesktopPlugin&) = delete;
  TauriWebviewDesktopPlugin& operator=(const TauriWebviewDesktopPlugin&) =
      delete;

  explicit TauriWebviewDesktopPlugin(
      flutter::PluginRegistrarWindows* registrar);

  ~TauriWebviewDesktopPlugin() override;

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  static void EventCallback(int64_t id,
                            const char* event_json,
                            void* user_data);

  flutter::PluginRegistrarWindows* registrar_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  HWND parent_window_ = nullptr;
};

}  // namespace flutter_webview_tauri_desktop

#endif  // FLUTTER_PLUGIN_TAURI_WEBVIEW_DESKTOP_PLUGIN_H_
