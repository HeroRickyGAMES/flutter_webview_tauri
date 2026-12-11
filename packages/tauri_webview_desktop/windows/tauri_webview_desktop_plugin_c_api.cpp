#include "include/tauri_webview_desktop/tauri_webview_desktop_plugin_c_api.h"

#include <flutter/plugin_registrar_windows.h>

#include "tauri_webview_desktop_plugin.h"

void TauriWebviewDesktopPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  tauri_webview_desktop::TauriWebviewDesktopPlugin::RegisterWithRegistrar(
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}
