#include "include/flutter_webview_tauri_desktop/tauri_webview_desktop_plugin.h"

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

#include <cstdint>
#include <cstdio>
#include <string>

#include "flutter_webview_tauri_core.h"

#define TAURI_WEBVIEW_DESKTOP_PLUGIN(obj)                                  \
  (G_TYPE_CHECK_INSTANCE_CAST((obj),                                       \
                              tauri_webview_desktop_plugin_get_type(),     \
                              TauriWebviewDesktopPlugin))

struct _TauriWebviewDesktopPlugin {
  GObject parent_instance;
  FlMethodChannel* channel;
  GtkFixed* overlay;
};

G_DEFINE_TYPE(TauriWebviewDesktopPlugin,
              tauri_webview_desktop_plugin,
              g_object_get_type())

namespace {

constexpr char kChannelName[] = "dev.tauriwebview/desktop";

void AppendJsonString(std::string* out, const gchar* value) {
  out->push_back('"');
  if (value != nullptr) {
    for (const gchar* cursor = value; *cursor != '\0'; ++cursor) {
      const auto character = static_cast<unsigned char>(*cursor);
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
  }
  out->push_back('"');
}

void AppendJsonValue(std::string* out, FlValue* value) {
  if (value == nullptr) {
    out->append("null");
    return;
  }
  switch (fl_value_get_type(value)) {
    case FL_VALUE_TYPE_NULL:
      out->append("null");
      break;
    case FL_VALUE_TYPE_BOOL:
      out->append(fl_value_get_bool(value) ? "true" : "false");
      break;
    case FL_VALUE_TYPE_INT:
      out->append(std::to_string(fl_value_get_int(value)));
      break;
    case FL_VALUE_TYPE_FLOAT: {
      // snprintf usa a virgula decimal do idioma do sistema (0,5 em pt_BR), o
      // que nao e JSON valido.
      char buffer[G_ASCII_DTOSTR_BUF_SIZE];
      out->append(
          g_ascii_dtostr(buffer, sizeof(buffer), fl_value_get_float(value)));
      break;
    }
    case FL_VALUE_TYPE_STRING:
      AppendJsonString(out, fl_value_get_string(value));
      break;
    case FL_VALUE_TYPE_LIST:
      out->push_back('[');
      for (size_t index = 0; index < fl_value_get_length(value); ++index) {
        if (index > 0) {
          out->push_back(',');
        }
        AppendJsonValue(out, fl_value_get_list_value(value, index));
      }
      out->push_back(']');
      break;
    case FL_VALUE_TYPE_MAP:
      out->push_back('{');
      for (size_t index = 0; index < fl_value_get_length(value); ++index) {
        if (index > 0) {
          out->push_back(',');
        }
        FlValue* key = fl_value_get_map_key(value, index);
        if (fl_value_get_type(key) == FL_VALUE_TYPE_STRING) {
          AppendJsonString(out, fl_value_get_string(key));
        } else {
          std::string key_json;
          AppendJsonValue(&key_json, key);
          AppendJsonString(out, key_json.c_str());
        }
        out->push_back(':');
        AppendJsonValue(out, fl_value_get_map_value(value, index));
      }
      out->push_back('}');
      break;
    default:
      // Lists of typed numbers and custom values are not used by the plugin.
      out->append("null");
      break;
  }
}

std::string ArgsToJson(FlValue* args) {
  std::string json;
  AppendJsonValue(&json, args);
  return json;
}

FlValue* Lookup(FlValue* args, const char* key) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return nullptr;
  }
  return fl_value_lookup_string(args, key);
}

int64_t IntArg(FlValue* args, const char* key, int64_t fallback = 0) {
  FlValue* value = Lookup(args, key);
  if (value == nullptr) {
    return fallback;
  }
  switch (fl_value_get_type(value)) {
    case FL_VALUE_TYPE_INT:
      return fl_value_get_int(value);
    case FL_VALUE_TYPE_FLOAT:
      return static_cast<int64_t>(fl_value_get_float(value));
    default:
      return fallback;
  }
}

double DoubleArg(FlValue* args, const char* key, double fallback = 0.0) {
  FlValue* value = Lookup(args, key);
  if (value == nullptr) {
    return fallback;
  }
  switch (fl_value_get_type(value)) {
    case FL_VALUE_TYPE_INT:
      return static_cast<double>(fl_value_get_int(value));
    case FL_VALUE_TYPE_FLOAT:
      return fl_value_get_float(value);
    default:
      return fallback;
  }
}

bool BoolArg(FlValue* args, const char* key, bool fallback = false) {
  FlValue* value = Lookup(args, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_BOOL) {
    return fallback;
  }
  return fl_value_get_bool(value);
}

const gchar* StringArg(FlValue* args, const char* key) {
  FlValue* value = Lookup(args, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_STRING) {
    return nullptr;
  }
  return fl_value_get_string(value);
}

const gchar* LastError() {
  const gchar* error = flutter_webview_tauri_core_last_error();
  return error == nullptr || error[0] == '\0' ? "Unknown native WebView error"
                                              : error;
}

void RespondError(FlMethodCall* method_call, const std::string& message) {
  fl_method_call_respond_error(method_call, "flutter_webview_tauri", message.c_str(),
                               nullptr, nullptr);
}

void RespondSuccess(FlMethodCall* method_call, FlValue* value = nullptr) {
  if (value == nullptr) {
    value = fl_value_new_null();
  }
  fl_method_call_respond_success(method_call, value, nullptr);
}

void EventCallback(int64_t id, const char* event_json, void* user_data) {
  auto* self = static_cast<TauriWebviewDesktopPlugin*>(user_data);
  if (self == nullptr || self->channel == nullptr || event_json == nullptr) {
    return;
  }
  g_autoptr(FlValue) args = fl_value_new_map();
  fl_value_set_string_take(args, "id", fl_value_new_int(id));
  fl_value_set_string_take(args, "payload", fl_value_new_string(event_json));
  // The response is ignored: events are fire-and-forget.
  fl_method_channel_invoke_method(self->channel, "event", args, nullptr, nullptr,
                                  nullptr);
}

GtkFixed* EnsureOverlay(FlPluginRegistrar* registrar) {
  FlView* view = fl_plugin_registrar_get_view(registrar);
  if (view == nullptr) {
    return nullptr;
  }
  GtkWidget* view_widget = GTK_WIDGET(view);
  GtkWidget* current_parent = gtk_widget_get_parent(view_widget);
  if (current_parent == nullptr) {
    return nullptr;
  }

  GtkWidget* fixed = gtk_fixed_new();
  gtk_widget_set_hexpand(fixed, TRUE);
  gtk_widget_set_vexpand(fixed, TRUE);
  gtk_widget_set_can_focus(fixed, FALSE);

  // O GtkOverlay cria uma GdkWindow de entrada para o filho de overlay
  // cobrindo toda a area do FlView. Sem pass-through essa janela intercepta
  // todo o mouse e os cliques nunca chegam ao Flutter (o app inteiro fica
  // sem resposta a cliques). Com pass-through, eventos fora do WebView vao
  // para o FlView; o WebView continua recebendo os seus pela propria
  // GdkWindow, que e uma subjanela da janela pass-through.
  auto add_overlay = [fixed](GtkOverlay* overlay) {
    gtk_overlay_add_overlay(overlay, fixed);
    gtk_overlay_set_overlay_pass_through(overlay, fixed, TRUE);
    gtk_widget_show(fixed);
  };

  // Se o runner ja colocou o FlView dentro de um GtkOverlay (recomendado),
  // apenas adiciona a camada transparente. Reparentar um FlView ja realizado
  // destroi a GdkWindow/superficie GL dele e faz o primeiro frame do Flutter
  // falhar (janela preta). O runner deste app ja cria esse GtkOverlay.
  if (GTK_IS_OVERLAY(current_parent)) {
    add_overlay(GTK_OVERLAY(current_parent));
    return GTK_FIXED(fixed);
  }

  GtkWidget* overlay = gtk_overlay_new();
  g_object_ref(view_widget);
  gtk_container_remove(GTK_CONTAINER(current_parent), view_widget);
  gtk_container_add(GTK_CONTAINER(overlay), view_widget);
  gtk_container_add(GTK_CONTAINER(current_parent), overlay);
  add_overlay(GTK_OVERLAY(overlay));
  gtk_widget_show_all(overlay);
  g_object_unref(view_widget);

  return GTK_FIXED(fixed);
}

void MethodCallHandler(FlMethodChannel* channel,
                       FlMethodCall* method_call,
                       gpointer user_data) {
  auto* self = TAURI_WEBVIEW_DESKTOP_PLUGIN(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);

  if (g_strcmp0(method, "create") == 0) {
    if (self->overlay == nullptr) {
      RespondError(method_call, "The GTK overlay is not available.");
      return;
    }
    const gchar* options = StringArg(args, "options");
    if (options == nullptr) {
      RespondError(method_call, "create requires the serialized options.");
      return;
    }
    const int32_t result = flutter_webview_tauri_core_create(
        IntArg(args, "id"), self->overlay, DoubleArg(args, "x"),
        DoubleArg(args, "y"), DoubleArg(args, "w"), DoubleArg(args, "h"),
        options, EventCallback, self);
    if (result != 0) {
      RespondError(method_call, LastError());
      return;
    }
    RespondSuccess(method_call);
    return;
  }

  if (g_strcmp0(method, "updateBounds") == 0) {
    const int32_t result = flutter_webview_tauri_core_set_bounds(
        IntArg(args, "id"), DoubleArg(args, "x"), DoubleArg(args, "y"),
        DoubleArg(args, "w"), DoubleArg(args, "h"),
        BoolArg(args, "visible", true) ? 1 : 0);
    if (result != 0) {
      RespondError(method_call, LastError());
      return;
    }
    RespondSuccess(method_call);
    return;
  }

  if (g_strcmp0(method, "dispose") == 0) {
    flutter_webview_tauri_core_destroy(IntArg(args, "id"));
    RespondSuccess(method_call);
    return;
  }

  if (g_strcmp0(method, "disposeAll") == 0) {
    flutter_webview_tauri_core_destroy_all();
    RespondSuccess(method_call);
    return;
  }

  if (g_strcmp0(method, "getUrl") == 0 ||
      g_strcmp0(method, "getTitle") == 0) {
    const int64_t id = IntArg(args, "id");
    char* value = g_strcmp0(method, "getUrl") == 0
                      ? flutter_webview_tauri_core_get_url(id)
                      : flutter_webview_tauri_core_get_title(id);
    if (value == nullptr) {
      RespondSuccess(method_call);
      return;
    }
    g_autofree gchar* copy = g_strdup(value);
    flutter_webview_tauri_core_free_string(value);
    RespondSuccess(method_call, fl_value_new_string(copy));
    return;
  }

  if (g_strcmp0(method, "canGoBack") == 0 ||
      g_strcmp0(method, "canGoForward") == 0) {
    const int64_t id = IntArg(args, "id");
    const bool can = g_strcmp0(method, "canGoBack") == 0
                         ? flutter_webview_tauri_core_can_go_back(id) != 0
                         : flutter_webview_tauri_core_can_go_forward(id) != 0;
    RespondSuccess(method_call, fl_value_new_bool(can));
    return;
  }

  const std::string json = ArgsToJson(args);
  const int32_t result =
      flutter_webview_tauri_core_command(IntArg(args, "id"), method, json.c_str());
  if (result != 0) {
    RespondError(method_call, LastError());
    return;
  }
  RespondSuccess(method_call);
}

}  // namespace

void tauri_webview_desktop_plugin_dispose(GObject* object) {
  auto* self = TAURI_WEBVIEW_DESKTOP_PLUGIN(object);
  g_clear_object(&self->channel);
  self->overlay = nullptr;
  G_OBJECT_CLASS(tauri_webview_desktop_plugin_parent_class)->dispose(object);
}

void tauri_webview_desktop_plugin_class_init(
    TauriWebviewDesktopPluginClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = tauri_webview_desktop_plugin_dispose;
}

void tauri_webview_desktop_plugin_init(TauriWebviewDesktopPlugin* self) {
  self->channel = nullptr;
  self->overlay = nullptr;
}

void tauri_webview_desktop_plugin_register_with_registrar(
    FlPluginRegistrar* registrar) {
  auto* plugin = TAURI_WEBVIEW_DESKTOP_PLUGIN(
      g_object_new(tauri_webview_desktop_plugin_get_type(), nullptr));

  plugin->overlay = EnsureOverlay(registrar);
  if (plugin->overlay == nullptr) {
    g_warning("flutter_webview_tauri: could not install the GTK overlay.");
  }

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  plugin->channel = fl_method_channel_new(
      fl_plugin_registrar_get_messenger(registrar), kChannelName,
      FL_METHOD_CODEC(codec));
  // O canal precisa segurar uma referencia do plugin. Sem o par
  // g_object_ref/g_object_unref, o g_object_unref abaixo finalizava o objeto
  // e o handler passava a ler memoria liberada: o metodo create falhava com
  // "The GTK overlay is not available." (ou usava lixo e chegava ao core
  // Rust, que abortava). Mesmo padrao dos plugins oficiais do Flutter.
  fl_method_channel_set_method_call_handler(
      plugin->channel, MethodCallHandler, g_object_ref(plugin), g_object_unref);

  g_object_unref(plugin);
}
