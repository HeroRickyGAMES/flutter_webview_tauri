#include "flutter_webview_tauri_desktop_plugin.h"

#include <flutter/plugin_registrar_windows.h>
#include <windows.h>

#include <cstdint>
#include <cstdio>
#include <string>
#include <variant>

#include "flutter_webview_tauri_core.h"

namespace flutter_webview_tauri_desktop {

namespace {

constexpr char kChannelName[] = "dev.tauriwebview/desktop";

void AppendJsonString(std::string* out, const std::string& value) {
  out->push_back('"');
  for (unsigned char character : value) {
    switch (character) {
      case '"':
        out->append("\\\"");
        break;
      case '\\':
        out->append("\\\\");
        break;
      case '\b':
        out->append("\\b");
        break;
      case '\f':
        out->append("\\f");
        break;
      case '\n':
        out->append("\\n");
        break;
      case '\r':
        out->append("\\r");
        break;
      case '\t':
        out->append("\\t");
        break;
      default:
        if (character < 0x20) {
          char buffer[7];
          std::snprintf(buffer, sizeof(buffer), "\\u%04x", character);
          out->append(buffer);
        } else {
          out->push_back(static_cast<char>(character));
        }
    }
  }
  out->push_back('"');
}

void AppendJsonValue(std::string* out, const flutter::EncodableValue& value);

void AppendJsonMap(std::string* out, const flutter::EncodableMap& map) {
  out->push_back('{');
  bool first = true;
  for (const auto& entry : map) {
    if (!first) {
      out->push_back(',');
    }
    first = false;
    const auto* key = std::get_if<std::string>(&entry.first);
    if (key != nullptr) {
      AppendJsonString(out, *key);
    } else {
      std::string key_json;
      AppendJsonValue(&key_json, entry.first);
      AppendJsonString(out, key_json);
    }
    out->push_back(':');
    AppendJsonValue(out, entry.second);
  }
  out->push_back('}');
}

void AppendJsonList(std::string* out, const flutter::EncodableList& list) {
  out->push_back('[');
  bool first = true;
  for (const auto& item : list) {
    if (!first) {
      out->push_back(',');
    }
    first = false;
    AppendJsonValue(out, item);
  }
  out->push_back(']');
}

void AppendJsonValue(std::string* out, const flutter::EncodableValue& value) {
  if (std::holds_alternative<std::monostate>(value)) {
    out->append("null");
  } else if (const auto* boolean = std::get_if<bool>(&value)) {
    out->append(*boolean ? "true" : "false");
  } else if (const auto* integer = std::get_if<int32_t>(&value)) {
    out->append(std::to_string(*integer));
  } else if (const auto* integer = std::get_if<int64_t>(&value)) {
    out->append(std::to_string(*integer));
  } else if (const auto* number = std::get_if<double>(&value)) {
    char buffer[64];
    std::snprintf(buffer, sizeof(buffer), "%.17g", *number);
    out->append(buffer);
  } else if (const auto* text = std::get_if<std::string>(&value)) {
    AppendJsonString(out, *text);
  } else if (const auto* list = std::get_if<flutter::EncodableList>(&value)) {
    AppendJsonList(out, *list);
  } else if (const auto* map = std::get_if<flutter::EncodableMap>(&value)) {
    AppendJsonMap(out, *map);
  } else {
    // Byte buffers are not used by the plugin protocol.
    out->append("null");
  }
}

std::string ArgsToJson(const flutter::EncodableValue* args) {
  std::string json;
  if (args == nullptr) {
    json.append("null");
  } else {
    AppendJsonValue(&json, *args);
  }
  return json;
}

const flutter::EncodableValue* Lookup(const flutter::EncodableMap& args,
                                      const char* key) {
  auto iterator = args.find(flutter::EncodableValue(std::string(key)));
  if (iterator == args.end()) {
    return nullptr;
  }
  return &iterator->second;
}

int64_t IntArg(const flutter::EncodableMap& args,
               const char* key,
               int64_t fallback = 0) {
  const auto* value = Lookup(args, key);
  if (value == nullptr) {
    return fallback;
  }
  if (const auto* integer = std::get_if<int32_t>(value)) {
    return *integer;
  }
  if (const auto* integer = std::get_if<int64_t>(value)) {
    return *integer;
  }
  if (const auto* number = std::get_if<double>(value)) {
    return static_cast<int64_t>(*number);
  }
  return fallback;
}

double DoubleArg(const flutter::EncodableMap& args,
                 const char* key,
                 double fallback = 0.0) {
  const auto* value = Lookup(args, key);
  if (value == nullptr) {
    return fallback;
  }
  if (const auto* number = std::get_if<double>(value)) {
    return *number;
  }
  if (const auto* integer = std::get_if<int32_t>(value)) {
    return static_cast<double>(*integer);
  }
  if (const auto* integer = std::get_if<int64_t>(value)) {
    return static_cast<double>(*integer);
  }
  return fallback;
}

bool BoolArg(const flutter::EncodableMap& args,
             const char* key,
             bool fallback = false) {
  const auto* value = Lookup(args, key);
  if (value == nullptr) {
    return fallback;
  }
  if (const auto* boolean = std::get_if<bool>(value)) {
    return *boolean;
  }
  return fallback;
}

const std::string* StringArg(const flutter::EncodableMap& args,
                             const char* key) {
  const auto* value = Lookup(args, key);
  if (value == nullptr) {
    return nullptr;
  }
  return std::get_if<std::string>(value);
}

std::string LastError() {
  const char* error = flutter_webview_tauri_core_last_error();
  if (error == nullptr || error[0] == '\0') {
    return "Unknown native WebView error";
  }
  return std::string(error);
}

}  // namespace

// static
void TauriWebviewDesktopPlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar) {
  auto plugin = std::make_unique<TauriWebviewDesktopPlugin>(registrar);

  plugin->channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          registrar->messenger(), kChannelName,
          &flutter::StandardMethodCodec::GetInstance());
  plugin->channel_->SetMethodCallHandler(
      [plugin_ptr = plugin.get()](
          const flutter::MethodCall<flutter::EncodableValue>& method_call,
          std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
              result) {
        plugin_ptr->HandleMethodCall(method_call, std::move(result));
      });

  registrar->AddPlugin(std::move(plugin));
}

TauriWebviewDesktopPlugin::TauriWebviewDesktopPlugin(
    flutter::PluginRegistrarWindows* registrar)
    : registrar_(registrar) {
  if (registrar_->GetView() != nullptr) {
    parent_window_ = registrar_->GetView()->GetNativeWindow();
  }
}

TauriWebviewDesktopPlugin::~TauriWebviewDesktopPlugin() {
  if (channel_ != nullptr) {
    channel_->SetMethodCallHandler(nullptr);
  }
  flutter_webview_tauri_core_destroy_all();
}

void TauriWebviewDesktopPlugin::EventCallback(int64_t id,
                                              const char* event_json,
                                              void* user_data) {
  auto* self = static_cast<TauriWebviewDesktopPlugin*>(user_data);
  if (self == nullptr || self->channel_ == nullptr || event_json == nullptr) {
    return;
  }
  flutter::EncodableMap payload;
  payload[flutter::EncodableValue(std::string("id"))] =
      flutter::EncodableValue(id);
  payload[flutter::EncodableValue(std::string("payload"))] =
      flutter::EncodableValue(std::string(event_json));
  self->channel_->InvokeMethod(
      "event", std::make_unique<flutter::EncodableValue>(payload));
}

void TauriWebviewDesktopPlugin::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const flutter::EncodableMap* args = nullptr;
  if (method_call.arguments() != nullptr) {
    args = std::get_if<flutter::EncodableMap>(method_call.arguments());
  }
  const flutter::EncodableMap empty;
  const flutter::EncodableMap& map = args == nullptr ? empty : *args;
  const std::string& method = method_call.method_name();

  if (method == "create") {
    if (parent_window_ == nullptr) {
      result->Error("flutter_webview_tauri",
                    "The Flutter Windows view is not available.");
      return;
    }
    const std::string* options = StringArg(map, "options");
    if (options == nullptr) {
      result->Error("flutter_webview_tauri",
                    "create requires the serialized options.");
      return;
    }
    const int32_t status = flutter_webview_tauri_core_create(
        IntArg(map, "id"), reinterpret_cast<void*>(parent_window_),
        DoubleArg(map, "x"), DoubleArg(map, "y"), DoubleArg(map, "w"),
        DoubleArg(map, "h"), options->c_str(), EventCallback, this);
    if (status != 0) {
      result->Error("flutter_webview_tauri", LastError());
      return;
    }
    result->Success();
    return;
  }

  if (method == "updateBounds") {
    const int32_t status = flutter_webview_tauri_core_set_bounds(
        IntArg(map, "id"), DoubleArg(map, "x"), DoubleArg(map, "y"),
        DoubleArg(map, "w"), DoubleArg(map, "h"),
        BoolArg(map, "visible", true) ? 1 : 0);
    if (status != 0) {
      result->Error("flutter_webview_tauri", LastError());
      return;
    }
    result->Success();
    return;
  }

  if (method == "dispose") {
    flutter_webview_tauri_core_destroy(IntArg(map, "id"));
    result->Success();
    return;
  }

  if (method == "disposeAll") {
    flutter_webview_tauri_core_destroy_all();
    result->Success();
    return;
  }

  if (method == "getUrl" || method == "getTitle") {
    const int64_t id = IntArg(map, "id");
    char* value = method == "getUrl" ? flutter_webview_tauri_core_get_url(id)
                                     : flutter_webview_tauri_core_get_title(id);
    if (value == nullptr) {
      result->Success();
      return;
    }
    std::string copy(value);
    flutter_webview_tauri_core_free_string(value);
    result->Success(flutter::EncodableValue(copy));
    return;
  }

  if (method == "canGoBack" || method == "canGoForward") {
    const int64_t id = IntArg(map, "id");
    const bool can = method == "canGoBack"
                         ? flutter_webview_tauri_core_can_go_back(id) != 0
                         : flutter_webview_tauri_core_can_go_forward(id) != 0;
    result->Success(flutter::EncodableValue(can));
    return;
  }

  const std::string args_json = ArgsToJson(method_call.arguments());
  const int32_t status =
      flutter_webview_tauri_core_command(IntArg(map, "id"), method.c_str(),
                                 args_json.c_str());
  if (status != 0) {
    result->Error("flutter_webview_tauri", LastError());
    return;
  }
  result->Success();
}

}  // namespace flutter_webview_tauri_desktop
