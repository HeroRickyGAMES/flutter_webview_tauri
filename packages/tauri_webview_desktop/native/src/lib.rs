//! Rust core for the `flutter_webview_tauri` Flutter plugin.
//!
//! The core is intentionally small: it owns a `wry::WebView` per Flutter
//! widget, forwards events as JSON to the C++ plugin glue and exposes a tiny C
//! ABI. All entry points must be called from the platform (main) thread.

use std::cell::RefCell;
use std::collections::HashMap;
use std::ffi::{c_char, c_void, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use serde::Deserialize;
use serde_json::{json, Value};
use wry::dpi::{PhysicalPosition, PhysicalSize};
use wry::{NewWindowResponse, PageLoadEvent, Rect, WebContext, WebView, WebViewBuilder};

type EventCallback = extern "C" fn(i64, *const c_char, *mut c_void);

#[derive(Clone, Copy)]
struct CallbackCtx {
    id: i64,
    callback: EventCallback,
    user_data: usize,
}

impl CallbackCtx {
    fn emit(&self, value: Value) {
        let json = serde_json::to_string(&value).unwrap_or_else(|_| "{}".to_owned());
        if let Ok(c_string) = CString::new(json) {
            (self.callback)(self.id, c_string.as_ptr(), self.user_data as *mut c_void);
        }
    }
}

#[derive(Default)]
struct ViewState {
    history: Vec<String>,
    index: usize,
    allowed_next: Option<String>,
    suppress_next: bool,
    last_url: String,
    overlay_visible: bool,
    paused: bool,
    /// Retângulo físico (x, y, w, h) pedido pelo Dart. No Linux/Wayland o
    /// GtkFixed pai pode realocar o filho com origem deslocada (overlay);
    /// o handler de size_allocate usa isto para impor a allocation certa.
    desired_bounds: Option<(f64, f64, f64, f64)>,
}

impl ViewState {
    fn push_history(&mut self, url: &str) {
        if self
            .history
            .get(self.index)
            .map(|current| current == url)
            .unwrap_or(false)
        {
            return;
        }
        self.history.truncate(self.index + 1);
        self.history.push(url.to_owned());
        self.index = self.history.len().saturating_sub(1);
        self.last_url = url.to_owned();
    }
}

struct ViewEntry {
    webview: WebView,
    callback: CallbackCtx,
    state: Arc<Mutex<ViewState>>,
    title: Arc<Mutex<String>>,
    memory_mode: String,
    cache_enabled: bool,
    /// O Flutter desenha os frames do WebView como imagem; a janela nativa
    /// precisa continuar visível para o WebKit seguir renderizando.
    snapshot_mode: bool,
}

#[derive(Clone, Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Settings {
    java_script_enabled: Option<bool>,
    transparent_background: Option<bool>,
    debugging_enabled: Option<bool>,
    user_agent: Option<String>,
    memory_mode: Option<String>,
    incognito: Option<bool>,
    data_directory: Option<String>,
    background_color: Option<i64>,
    intercept_navigation: Option<bool>,
    cache_enabled: Option<bool>,
    /// Flags específicas de implementação (ex.: renderMode=snapshot).
    extra: Option<HashMap<String, String>>,
}

#[derive(Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Options {
    initial_url: Option<String>,
    initial_html: Option<String>,
    base_url: Option<String>,
    headers: Option<HashMap<String, String>>,
    settings: Option<Settings>,
}

thread_local! {
    static VIEWS: RefCell<HashMap<i64, ViewEntry>> = RefCell::new(HashMap::new());
    static CONTEXT: RefCell<Option<WebContext>> = RefCell::new(None);
    static LAST_ERROR: RefCell<CString> = RefCell::new(CString::new("").unwrap());
}

fn set_last_error(message: impl AsRef<str>) {
    let message = message.as_ref();
    LAST_ERROR.with(|slot| {
        *slot.borrow_mut() = CString::new(message)
            .unwrap_or_else(|_| CString::new("native WebView error").unwrap());
    });
}

fn guard_i32(f: impl FnOnce() -> i32) -> i32 {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(value) => value,
        Err(_) => {
            set_last_error("panic in the native WebView core");
            -1
        }
    }
}

fn guard_ptr(f: impl FnOnce() -> *mut c_char) -> *mut c_char {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(value) => value,
        Err(_) => {
            set_last_error("panic in the native WebView core");
            std::ptr::null_mut()
        }
    }
}

unsafe fn read_string(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    CStr::from_ptr(ptr).to_str().ok().map(str::to_owned)
}

fn alloc_string(value: String) -> *mut c_char {
    match CString::new(value) {
        Ok(value) => value.into_raw(),
        Err(_) => std::ptr::null_mut(),
    }
}

fn parse_headers(headers: Option<HashMap<String, String>>) -> http::HeaderMap {
    let mut map = http::HeaderMap::new();
    if let Some(headers) = headers {
        for (name, value) in headers {
            let Ok(name) = http::header::HeaderName::from_bytes(name.as_bytes()) else {
                continue;
            };
            let Ok(value) = http::header::HeaderValue::from_str(&value) else {
                continue;
            };
            map.insert(name, value);
        }
    }
    map
}

fn escape_html_attribute(value: &str) -> String {
    value
        .replace('&', "&amp;")
        .replace('"', "&quot;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

fn with_base(html: &str, base: &str) -> String {
    if html.contains("<base ") {
        return html.to_owned();
    }
    let tag = format!("<base href=\"{}\">", escape_html_attribute(base));
    let lower = html.to_ascii_lowercase();
    if let Some(position) = lower.find("<head>") {
        let insert_at = position + "<head>".len();
        let mut result = String::with_capacity(html.len() + tag.len());
        result.push_str(&html[..insert_at]);
        result.push_str(&tag);
        result.push_str(&html[insert_at..]);
        return result;
    }
    format!("{tag}{html}")
}

fn js_string(value: &str) -> String {
    serde_json::to_string(value).unwrap_or_else(|_| "\"\"".to_owned())
}

fn parse_args(args_json: Option<String>) -> Value {
    args_json
        .and_then(|json| serde_json::from_str(&json).ok())
        .unwrap_or(Value::Null)
}

fn args_str<'a>(args: &'a Value, key: &str) -> Option<&'a str> {
    args.get(key).and_then(Value::as_str)
}

fn apply_visibility(entry: &ViewEntry) {
    let (overlay_visible, paused) = {
        let state = entry.state.lock().unwrap_or_else(|error| error.into_inner());
        (state.overlay_visible, state.paused)
    };
    // No modo snapshot a janela nativa fica atrás do Flutter e precisa
    // continuar mapeada: escondê-la faria o WebKit parar de renderizar e o
    // Dart ficaria sem frames para desenhar.
    let visible = entry.snapshot_mode || (overlay_visible && !paused);
    let _ = entry.webview.set_visible(visible);

    #[cfg(target_os = "windows")]
    {
        use wry::{MemoryUsageLevel, WebViewExtWindows};
        let level = if visible && entry.memory_mode != "low" {
            MemoryUsageLevel::Normal
        } else {
            MemoryUsageLevel::Low
        };
        let _ = entry.webview.set_memory_usage_level(level);
    }

    #[cfg(target_os = "linux")]
    {
        // Hiding the GTK widget stops WebKit from painting and lets the web
        // process be throttled by the compositor.
        if !visible {
            let _ = entry.webview.set_visible(false);
        }
    }
}

/// Codifica bytes em base64 padrão, sem dependência externa.
#[cfg(target_os = "linux")]
fn base64_encode(input: &[u8]) -> String {
    const TABLE: &[u8; 64] =
        b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(input.len().div_ceil(3) * 4);
    for chunk in input.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = *chunk.get(1).unwrap_or(&0) as u32;
        let b2 = *chunk.get(2).unwrap_or(&0) as u32;
        let triple = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((triple >> 18) & 0x3f) as usize] as char);
        out.push(TABLE[((triple >> 12) & 0x3f) as usize] as char);
        out.push(if chunk.len() > 1 {
            TABLE[((triple >> 6) & 0x3f) as usize] as char
        } else {
            '='
        });
        out.push(if chunk.len() > 2 {
            TABLE[(triple & 0x3f) as usize] as char
        } else {
            '='
        });
    }
    out
}

/// Espelha o WebView para o Flutter enviando frames como imagem.
///
/// A janela nativa do WebView fica atrás da superfície do Flutter (o GTK
/// levanta o FlView quando a janela recebe foco), então ela não serve como
/// camada visível. Aqui o WebView continua rodando (o vídeo toca) e cada frame
/// renderizado é enviado por evento ao Dart, que desenha a imagem dentro da
/// árvore do Flutter. Funciona igual em Wayland e X11, não depende da ordem
/// das janelas nativas e permite renderizar em resolução maior que a exibida.
#[cfg(target_os = "linux")]
fn start_snapshot_stream(webview: &WebView, callback: CallbackCtx, fps: u32) {
    use gtk::prelude::*;
    use webkit2gtk::{SnapshotOptions, SnapshotRegion, WebViewExt};
    use wry::WebViewExtUnix;

    let weak = webview.webview().downgrade();
    let in_flight = std::rc::Rc::new(std::cell::Cell::new(false));
    let interval = std::time::Duration::from_millis((1000 / fps.clamp(1, 30)) as u64);

    gtk::glib::timeout_add_local(interval, move || {
        let Some(native) = weak.upgrade() else {
            return gtk::glib::ControlFlow::Break;
        };
        if in_flight.get() {
            return gtk::glib::ControlFlow::Continue;
        }
        in_flight.set(true);
        let in_flight = in_flight.clone();
        native.snapshot(
            SnapshotRegion::Visible,
            SnapshotOptions::empty(),
            None::<&gtk::gio::Cancellable>,
            move |result| {
                in_flight.set(false);
                let Ok(surface) = result else { return };
                let Ok(image) = gtk::cairo::ImageSurface::try_from(surface) else {
                    return;
                };
                let (width, height) = (image.width(), image.height());
                let cell = std::cell::RefCell::new(Vec::new());
                let _ = image.with_data(|data| {
                    let mut rgba = Vec::with_capacity(data.len());
                    for pixel in data.chunks_exact(4) {
                        // Cairo ARGB32 (BGRA no little-endian) -> RGBA.
                        rgba.extend_from_slice(&[pixel[2], pixel[1], pixel[0], 255]);
                    }
                    *cell.borrow_mut() = rgba;
                });
                let rgba = cell.into_inner();
                if rgba.is_empty() {
                    return;
                }
                callback.emit(json!({
                    "type": "frame",
                    "width": width,
                    "height": height,
                    "data": base64_encode(&rgba),
                }));
            },
        );
        gtk::glib::ControlFlow::Continue
    });
}

#[cfg(target_os = "linux")]
fn tune_linux(webview: &WebView, memory_mode: &str, cache_enabled: bool) {
    use gtk::prelude::WidgetExt;
    use webkit2gtk::{CacheModel, ProcessModel, SettingsExt, WebContextExt, WebViewExt};
    use wry::WebViewExtUnix;

    let native = webview.webview();
    // Força um novo ciclo de alocação do GtkFixed pai: sem isso, em
    // Wayland o filho pode permanecer com allocation 0x0 (foi o que o
    // bounds() logo após a criação reportou) e nunca pintar.
    if let Some(parent) = native.parent() {
        parent.queue_resize();
    }
    if let Some(settings) = WebViewExt::settings(&native) {
        settings.set_enable_page_cache(cache_enabled);
        // Wayland: com hardware acceleration o WebKitGTK tenta apresentar
        // via dmabuf/EGL e, em GPUs hibridas (Intel+NVIDIA), a superficie
        // fica preta mesmo com allocation/visibilidade corretas — a pagina
        // carrega mas nada pinta. Software rendering pinta em qualquer
        // compositor; o custo e CPU, aceitavel para o player embutido.
        settings.set_hardware_acceleration_policy(
            webkit2gtk::HardwareAccelerationPolicy::Never,
        );
    }
    if memory_mode == "low" {
        if let Some(context) = native.context() {
            let _ = context.set_cache_model(CacheModel::DocumentViewer);
            let _ = context.set_process_model(ProcessModel::SharedSecondaryProcess);
            #[allow(deprecated)]
            let _ = context.set_web_process_count_limit(1);
        }
    }
}

#[cfg(target_os = "windows")]
fn tune_windows(webview: &WebView, memory_mode: &str, paused: bool) {
    use wry::{MemoryUsageLevel, WebViewExtWindows};
    let level = if memory_mode == "low" || paused {
        MemoryUsageLevel::Low
    } else {
        MemoryUsageLevel::Normal
    };
    let _ = webview.set_memory_usage_level(level);
}

/// Canal reservado aos eventos do próprio plugin; a página não pode usá-lo.
const RESERVED_CHANNEL: &str = "tauriwebview:";
const NEW_WINDOW_CHANNEL: &str = "tauriwebview:newWindow";

/// Repassa ao WebView um clique que o usuário deu na imagem espelhada.
///
/// `fx`/`fy` são a posição relativa (0..1) dentro da imagem. No modo snapshot
/// a janela nativa não recebe o mouse, então o Dart envia o toque e aqui ele
/// vira um clique primário na mesma posição da página.
#[cfg(target_os = "linux")]
fn forward_click(webview: &WebView, fx: f64, fy: f64) -> Result<(), String> {
    use gtk::gdk::ffi as gdk;
    use gtk::glib::translate::ToGlibPtr;
    use gtk::prelude::*;
    use wry::WebViewExtUnix;

    if !(0.0..=1.0).contains(&fx) || !(0.0..=1.0).contains(&fy) {
        return Err("click requires x and y between 0 and 1".to_owned());
    }
    let widget = webview.webview();
    let window = widget
        .window()
        .ok_or_else(|| "The WebView is not realized.".to_owned())?;
    let pointer = window
        .display()
        .default_seat()
        .and_then(|seat| seat.pointer())
        .ok_or_else(|| "No pointer device is available.".to_owned())?;
    let x = fx * f64::from(widget.allocated_width());
    let y = fy * f64::from(widget.allocated_height());
    let (_, origin_x, origin_y) = window.origin();
    let time = (gtk::glib::monotonic_time() / 1000) as u32;

    for (kind, state) in [
        (gdk::GDK_BUTTON_PRESS, 0),
        (gdk::GDK_BUTTON_RELEASE, gdk::GDK_BUTTON1_MASK),
    ] {
        // SAFETY: o evento é criado e liberado aqui; `gdk_event_free` solta a
        // referência da janela adicionada por `to_glib_full`.
        unsafe {
            let event = gdk::gdk_event_new(kind);
            let button = &mut (*event).button;
            button.window = window.to_glib_full();
            button.time = time;
            button.x = x;
            button.y = y;
            button.x_root = f64::from(origin_x) + x;
            button.y_root = f64::from(origin_y) + y;
            button.state = state;
            button.button = 1;
            gdk::gdk_event_set_device(event, pointer.to_glib_none().0);
            gtk::ffi::gtk_widget_event(
                widget.upcast_ref::<gtk::Widget>().to_glib_none().0,
                event,
            );
            gdk::gdk_event_free(event);
        }
    }
    Ok(())
}

fn interceptor_script() -> &'static str {
    r#"
(function () {
  if (window.tauriWebView) { return; }
  function post(payload) {
    try { window.ipc.postMessage(JSON.stringify(payload)); } catch (e) {}
  }
  window.tauriWebView = {
    postMessage: function (channel, message) {
      post({ kind: 'message', channel: String(channel), message: String(message) });
    },
    onMessage: function (handler) {
      window.addEventListener('tauriwebview:message', function (event) {
        handler(event.detail.channel, event.detail.message);
      });
    }
  };
  ['log', 'info', 'warn', 'error'].forEach(function (level) {
    var original = console[level];
    console[level] = function () {
      var text;
      try {
        text = Array.prototype.map.call(arguments, function (value) {
          try {
            return typeof value === 'object' ? JSON.stringify(value) : String(value);
          } catch (e) {
            return String(value);
          }
        }).join(' ');
      } catch (e) {
        text = '';
      }
      post({ kind: 'console', level: level, message: text, source: location.href });
      return original.apply(console, arguments);
    };
  });
  window.addEventListener('error', function (event) {
    post({
      kind: 'error',
      code: -1,
      description: event.message || 'JavaScript error',
      url: event.filename || location.href,
      isFatal: false
    });
  });
  window.addEventListener('unhandledrejection', function (event) {
    post({
      kind: 'error',
      code: -1,
      description: 'Unhandled promise rejection: ' + String(event.reason),
      url: location.href,
      isFatal: false
    });
  });
})();
"#
}

fn build_builder<'a>(
    builder: WebViewBuilder<'a>,
    callback: CallbackCtx,
    state: Arc<Mutex<ViewState>>,
    title: Arc<Mutex<String>>,
    settings: &Settings,
    initial: &Options,
) -> WebViewBuilder<'a> {
    let memory_mode = settings.memory_mode.clone().unwrap_or_else(|| "low".to_owned());
    let intercept = settings.intercept_navigation.unwrap_or(false);
    let cache_enabled = settings.cache_enabled.unwrap_or(true);

    let mut builder = builder
        .with_focused(false)
        .with_clipboard(true)
        .with_devtools(settings.debugging_enabled.unwrap_or(false))
        .with_initialization_script(interceptor_script());

    if !settings.java_script_enabled.unwrap_or(true) {
        builder = builder.with_javascript_disabled();
    }
    if settings.transparent_background.unwrap_or(false) {
        builder = builder.with_transparent(true);
    } else if let Some(color) = settings.background_color {
        let value = color as u32;
        let rgba = (
            ((value >> 16) & 0xff) as u8,
            ((value >> 8) & 0xff) as u8,
            (value & 0xff) as u8,
            ((value >> 24) & 0xff) as u8,
        );
        builder = builder.with_background_color(rgba);
    }
    if let Some(user_agent) = &settings.user_agent {
        if !user_agent.is_empty() {
            builder = builder.with_user_agent(user_agent.clone());
        }
    }
    if settings.incognito.unwrap_or(false) {
        builder = builder.with_incognito(true);
    }
    if memory_mode == "low" {
        builder = builder.with_background_throttling(wry::BackgroundThrottlingPolicy::Suspend);
    }

    let ipc_callback = callback;
    builder = builder.with_ipc_handler(move |request| {
        let Ok(value) = serde_json::from_str::<Value>(request.body()) else {
            return;
        };
        let kind = value.get("kind").and_then(Value::as_str).unwrap_or("");
        let channel = value.get("channel").and_then(Value::as_str).unwrap_or("");
        if channel.starts_with(RESERVED_CHANNEL) {
            return;
        }
        match kind {
            "message" => ipc_callback.emit(json!({
                "type": "message",
                "channel": channel,
                "message": value.get("message").and_then(Value::as_str).unwrap_or(""),
            })),
            "console" => ipc_callback.emit(json!({
                "type": "consoleMessage",
                "message": {
                    "level": value.get("level").and_then(Value::as_str).unwrap_or("log"),
                    "message": value.get("message").and_then(Value::as_str).unwrap_or(""),
                    "source": value.get("source").and_then(Value::as_str).unwrap_or(""),
                    "line": 0,
                },
            })),
            "error" => ipc_callback.emit(json!({
                "type": "error",
                "code": value.get("code").and_then(Value::as_i64).unwrap_or(-1),
                "description": value.get("description").and_then(Value::as_str).unwrap_or("JavaScript error"),
                "url": value.get("url").and_then(Value::as_str).unwrap_or(""),
                "isFatal": value.get("isFatal").and_then(Value::as_bool).unwrap_or(false),
            })),
            _ => {}
        }
    });

    let reports_new_window = settings
        .extra
        .as_ref()
        .and_then(|extra| extra.get("newWindow"))
        .is_some_and(|mode| mode == "message");
    if reports_new_window {
        builder = builder.with_new_window_req_handler(move |url, _| {
            callback.emit(json!({
                "type": "message",
                "channel": NEW_WINDOW_CHANNEL,
                "message": url,
            }));
            NewWindowResponse::Deny
        });
    }

    let nav_callback = callback;
    let nav_state = state.clone();
    builder = builder.with_navigation_handler(move |url| {
        let mut state = nav_state.lock().unwrap_or_else(|error| error.into_inner());
        if state.suppress_next {
            state.suppress_next = false;
            state.last_url = url;
            return true;
        }
        if state.allowed_next.as_deref() == Some(url.as_str()) {
            state.allowed_next = None;
            state.push_history(&url);
            return true;
        }
        if !intercept {
            state.push_history(&url);
            return true;
        }
        drop(state);
        nav_callback.emit(json!({ "type": "navigationRequest", "url": url }));
        false
    });

    let load_callback = callback;
    let load_state = state.clone();
    builder = builder.with_on_page_load_handler(move |event, url| {
        {
            let mut state = load_state.lock().unwrap_or_else(|error| error.into_inner());
            state.last_url = url.clone();
        }
        match event {
            PageLoadEvent::Started => {
                load_callback.emit(json!({ "type": "pageStarted", "url": url }));
                load_callback.emit(json!({ "type": "urlChanged", "url": url }));
                load_callback.emit(json!({ "type": "progress", "progress": 10 }));
            }
            PageLoadEvent::Finished => {
                load_callback.emit(json!({ "type": "pageFinished", "url": url }));
                load_callback.emit(json!({ "type": "progress", "progress": 100 }));
            }
        }
    });

    let title_callback = callback;
    let title_state = title.clone();
    builder = builder.with_document_title_changed_handler(move |new_title| {
        *title_state
            .lock()
            .unwrap_or_else(|error| error.into_inner()) = new_title.clone();
        title_callback.emit(json!({ "type": "titleChanged", "title": new_title }));
    });

    if let Some(html) = &initial.initial_html {
        let html = match &initial.base_url {
            Some(base) if !base.is_empty() => with_base(html, base),
            _ => html.clone(),
        };
        builder = builder.with_html(html);
    } else if let Some(url) = &initial.initial_url {
        let headers = parse_headers(initial.headers.clone());
        builder = if headers.is_empty() {
            builder.with_url(url.clone())
        } else {
            builder.with_url_and_headers(url.clone(), headers)
        };
    } else {
        builder = builder.with_url("about:blank");
    }

    let _ = cache_enabled;
    builder
}

fn create_view(
    id: i64,
    parent: *mut c_void,
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    options: Options,
    callback: EventCallback,
    user_data: *mut c_void,
) -> Result<ViewEntry, String> {
    if parent.is_null() {
        return Err("The native parent view is not available.".to_owned());
    }

    let settings = options.settings.clone().unwrap_or_default();
    let memory_mode = settings.memory_mode.clone().unwrap_or_else(|| "low".to_owned());
    let cache_enabled = settings.cache_enabled.unwrap_or(true);
    let title = Arc::new(Mutex::new(String::new()));
    let mut view_state = ViewState {
        overlay_visible: true,
        ..ViewState::default()
    };

    if let Some(url) = &options.initial_url {
        view_state.push_history(url);
        view_state.allowed_next = Some(url.clone());
    } else if let Some(base) = &options.base_url {
        view_state.push_history(base);
    } else if options.initial_html.is_some() {
        view_state.push_history("about:blank");
    }

    let state = Arc::new(Mutex::new(view_state));
    let callback_ctx = CallbackCtx {
        id,
        callback,
        user_data: user_data as usize,
    };
    let rect = Rect {
        position: PhysicalPosition::new(x as i32, y as i32).into(),
        size: PhysicalSize::new(width.max(1.0) as u32, height.max(1.0) as u32).into(),
    };
    let data_directory = settings.data_directory.clone().map(PathBuf::from);

    #[cfg(target_os = "linux")]
    {
        // O runner do Flutter inicializa o GTK pela API C (GtkApplication),
        // entao o gtk-rs nao sabe que o GTK ja esta inicializado. O
        // WebContext::new do wry chama ApplicationInfo::new(), que dispara
        // "GTK has not been initialized. Call gtk::init first." e aborta o
        // app. Chamar init aqui e no-op quando o GTK ja esta inicializado.
        if !gtk::is_initialized() {
            gtk::init().map_err(|error| format!("Could not initialize GTK: {error}"))?;
        }
    }

    // Linux/Wayland: sem o renderer dmabuf o WebKitGTK usa o caminho de
    // compositing compativel com qualquer compositor/GPU. Precisa estar
    // no ambiente antes do primeiro WebView (o WebProcess herda o env do
    // processo UI na criacao). Ver tune_linux (hardware acceleration).
    #[cfg(target_os = "linux")]
    std::env::set_var("WEBKIT_DISABLE_DMABUF_RENDERER", "1");

    let webview = CONTEXT.with(|slot| {
        let mut slot = slot.borrow_mut();
        let context = slot.get_or_insert_with(|| WebContext::new(data_directory));
        let builder = WebViewBuilder::new_with_web_context(context)
            .with_bounds(rect)
            .with_visible(true);
        let builder = build_builder(
            builder,
            callback_ctx,
            state.clone(),
            title.clone(),
            &settings,
            &options,
        );

        #[cfg(target_os = "linux")]
        let webview = {
            use gtk::glib::translate::FromGlibPtrNone;
            use wry::WebViewBuilderExtUnix;
            let fixed: gtk::Fixed =
                unsafe { gtk::Fixed::from_glib_none(parent as *mut gtk::ffi::GtkFixed) };
            builder
                .build_gtk(&fixed)
                .map_err(|error| format!("WebKitGTK could not create the WebView: {error}"))?
        };

        #[cfg(target_os = "windows")]
        let webview = {
            use std::num::NonZeroIsize;
            use wry::raw_window_handle::{
                HandleError, HasWindowHandle, RawWindowHandle, Win32WindowHandle, WindowHandle,
            };

            struct ParentWindow(isize);
            impl HasWindowHandle for ParentWindow {
                fn window_handle(&self) -> Result<WindowHandle<'_>, HandleError> {
                    let handle = Win32WindowHandle::new(
                        NonZeroIsize::new(self.0).ok_or(HandleError::Unavailable)?,
                    );
                    Ok(unsafe { WindowHandle::borrow_raw(RawWindowHandle::Win32(handle)) })
                }
            }

            let parent = ParentWindow(parent as isize);
            builder
                .build_as_child(&parent)
                .map_err(|error| format!("WebView2 could not create the WebView: {error}"))?
        };

        Ok::<WebView, String>(webview)
    })?;

    #[cfg(target_os = "linux")]
    tune_linux(&webview, &memory_mode, cache_enabled);
    // Linux/Wayland: o GtkFixed pai (filho do GtkOverlay) pode realocar o
    // WebView com origem deslocada ou tamanho 0x0 — a pagina carrega, mas
    // nada pinta. Impomos a allocation desejada (retangulo fisico do Dart
    // convertido para logico) sempre que o container alocar diferente.
    #[cfg(target_os = "linux")]
    {
        use gtk::prelude::WidgetExt;
        use wry::WebViewExtUnix;
        {
            let mut st = state.lock().unwrap_or_else(|error| error.into_inner());
            st.desired_bounds = Some((x, y, width, height));
        }
        let native = webview.webview();
        let st = state.clone();
        native.connect_size_allocate(move |w, alloc| {
            let desired = {
                let s = st.lock().unwrap_or_else(|error| error.into_inner());
                s.desired_bounds
            };
            if let Some((dx, dy, dw, dh)) = desired {
                let scale = w.scale_factor() as f64;
                let (lx, ly, lw, lh) = (
                    (dx / scale) as i32,
                    (dy / scale) as i32,
                    (dw / scale) as i32,
                    (dh / scale) as i32,
                );
                if alloc.x() != lx || alloc.y() != ly || alloc.width() != lw || alloc.height() != lh {
                    let correction = gtk::Allocation::new(lx, ly, lw, lh);
                    let wc = w.clone();
                    gtk::glib::source::idle_add_local_once(move || {
                        wc.size_allocate(&correction);
                    });
                }
            }
        });
    }
    #[cfg(target_os = "windows")]
    tune_windows(&webview, &memory_mode, false);

    let extra = settings.extra.clone().unwrap_or_default();
    let snapshot_mode = cfg!(target_os = "linux")
        && extra
            .get("renderMode")
            .map(|mode| mode == "snapshot")
            .unwrap_or(false);

    #[cfg(target_os = "linux")]
    if snapshot_mode {
        // A janela nativa continua mapeada (o WebKit precisa dela para
        // renderizar), mas fica totalmente transparente: quem o usuário vê é
        // a imagem desenhada pelo Flutter. Sem isso, quando o GTK a coloca
        // acima do FlView, ela aparece cortada/desenquadrada por cima da barra.
        use gtk::prelude::WidgetExt;
        use wry::WebViewExtUnix;
        webview.webview().set_opacity(0.0);
        let fps = extra
            .get("snapshotFps")
            .and_then(|value| value.parse::<u32>().ok())
            .unwrap_or(12);
        start_snapshot_stream(&webview, callback_ctx, fps);
    }

    Ok(ViewEntry {
        webview,
        callback: callback_ctx,
        state,
        title,
        memory_mode,
        cache_enabled,
        snapshot_mode,
    })
}

#[no_mangle]
pub extern "C" fn flutter_webview_tauri_core_create(
    id: i64,
    parent: *mut c_void,
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    options_json: *const c_char,
    callback: Option<EventCallback>,
    user_data: *mut c_void,
) -> i32 {
    guard_i32(|| {
        let Some(callback) = callback else {
            set_last_error("Missing event callback.");
            return -1;
        };
        let Some(options_json) = (unsafe { read_string(options_json) }) else {
            set_last_error("Missing creation options.");
            return -1;
        };
        let options: Options = match serde_json::from_str(&options_json) {
            Ok(options) => options,
            Err(error) => {
                set_last_error(format!("Invalid creation options: {error}"));
                return -1;
            }
        };

        // A new widget can reuse the id only after the old one was disposed.
        flutter_webview_tauri_core_destroy(id);

        match create_view(id, parent, x, y, width, height, options, callback, user_data) {
            Ok(entry) => {
                VIEWS.with(|views| {
                    views.borrow_mut().insert(id, entry);
                });
                0
            }
            Err(error) => {
                set_last_error(error);
                -1
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn flutter_webview_tauri_core_set_bounds(
    id: i64,
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    visible: i32,
) -> i32 {
    guard_i32(|| {
        VIEWS.with(|views| {
            let views = views.borrow();
            let Some(entry) = views.get(&id) else {
                set_last_error("Unknown WebView id.");
                return -1;
            };
            {
                let mut state = entry.state.lock().unwrap_or_else(|error| error.into_inner());
                state.overlay_visible = visible != 0;
            }
            let rect = Rect {
                position: PhysicalPosition::new(x as i32, y as i32).into(),
                size: PhysicalSize::new(width.max(1.0) as u32, height.max(1.0) as u32).into(),
            };
            if let Err(error) = entry.webview.set_bounds(rect) {
                set_last_error(format!("Could not resize the WebView: {error}"));
                return -1;
            }
            // Registra o retângulo desejado: o handler de size_allocate
            // (create_view) impõe esta allocation no Linux/Wayland.
            #[cfg(target_os = "linux")]
            {
                let mut state =
                    entry.state.lock().unwrap_or_else(|error| error.into_inner());
                state.desired_bounds = Some((x, y, width, height));
            }
            apply_visibility(entry);
            0
        })
    })
}

fn command_impl(entry: &mut ViewEntry, method: &str, args: &Value) -> Result<(), String> {
    match method {
        #[cfg(target_os = "linux")]
        "click" => {
            let coordinate = |key| args.get(key).and_then(Value::as_f64).unwrap_or(-1.0);
            forward_click(&entry.webview, coordinate("x"), coordinate("y"))
        }
        "loadUrl" => {
            let url = args_str(args, "url").ok_or_else(|| "loadUrl requires a url".to_owned())?;
            let headers = args
                .get("headers")
                .and_then(Value::as_object)
                .map(|map| {
                    map.iter()
                        .filter_map(|(key, value)| {
                            value.as_str().map(|value| (key.clone(), value.to_owned()))
                        })
                        .collect::<HashMap<_, _>>()
                });
            {
                let mut state = entry.state.lock().unwrap_or_else(|error| error.into_inner());
                state.allowed_next = Some(url.to_owned());
                state.push_history(url);
            }
            let headers = parse_headers(headers);
            if headers.is_empty() {
                entry
                    .webview
                    .load_url(url)
                    .map_err(|error| format!("Could not load the URL: {error}"))
            } else {
                entry
                    .webview
                    .load_url_with_headers(url, headers)
                    .map_err(|error| format!("Could not load the URL: {error}"))
            }
        }
        "loadHtml" => {
            let html = args_str(args, "html").unwrap_or("");
            let html = match args_str(args, "baseUrl") {
                Some(base) if !base.is_empty() => with_base(html, base),
                _ => html.to_owned(),
            };
            {
                let mut state = entry.state.lock().unwrap_or_else(|error| error.into_inner());
                state.history.clear();
                state.index = 0;
                state.push_history(
                    args_str(args, "baseUrl")
                        .filter(|value| !value.is_empty())
                        .unwrap_or("about:blank"),
                );
            }
            entry
                .webview
                .load_html(&html)
                .map_err(|error| format!("Could not load the HTML: {error}"))
        }
        "reload" => entry
            .webview
            .reload()
            .map_err(|error| format!("Could not reload the page: {error}")),
        "goBack" => {
            {
                let mut state = entry.state.lock().unwrap_or_else(|error| error.into_inner());
                if state.index == 0 {
                    return Ok(());
                }
                state.index -= 1;
                state.suppress_next = true;
            }
            entry
                .webview
                .evaluate_script("history.back()")
                .map_err(|error| format!("Could not go back: {error}"))
        }
        "goForward" => {
            {
                let mut state = entry.state.lock().unwrap_or_else(|error| error.into_inner());
                if state.index + 1 >= state.history.len() {
                    return Ok(());
                }
                state.index += 1;
                state.suppress_next = true;
            }
            entry
                .webview
                .evaluate_script("history.forward()")
                .map_err(|error| format!("Could not go forward: {error}"))
        }
        "setUserAgent" => {
            // wry does not expose a setter after creation. Returning success
            // keeps the Dart API idempotent; apply the agent at creation time.
            Ok(())
        }
        "setJavaScriptEnabled" => {
            // Same as above: a WebView is created with the desired setting.
            Ok(())
        }
        "clearCache" | "clearCookies" => entry
            .webview
            .clear_all_browsing_data()
            .map_err(|error| format!("Could not clear browsing data: {error}")),
        "setPaused" => {
            let paused = args.get("paused").and_then(Value::as_bool).unwrap_or(false);
            {
                let mut state = entry.state.lock().unwrap_or_else(|error| error.into_inner());
                state.paused = paused;
            }
            apply_visibility(entry);
            Ok(())
        }
        "trimMemory" => {
            #[cfg(target_os = "windows")]
            if entry.memory_mode == "low" {
                tune_windows(&entry.webview, &entry.memory_mode, true);
            }
            #[cfg(target_os = "linux")]
            if entry.memory_mode == "low" {
                let _ = entry.webview.evaluate_script("window.gc && window.gc()");
            }
            Ok(())
        }
        "postMessage" => {
            let channel = args_str(args, "channel").unwrap_or("");
            let message = args_str(args, "message").unwrap_or("");
            let script = format!(
                "window.dispatchEvent(new CustomEvent('tauriwebview:message', {{ detail: {{ channel: {}, message: {} }} }}));",
                js_string(channel),
                js_string(message)
            );
            entry
                .webview
                .evaluate_script(&script)
                .map_err(|error| format!("Could not post a message: {error}"))
        }
        "continueNavigation" => {
            let url = args_str(args, "url").unwrap_or("");
            if url.is_empty() {
                return Ok(());
            }
            {
                let mut state = entry.state.lock().unwrap_or_else(|error| error.into_inner());
                state.allowed_next = Some(url.to_owned());
                state.push_history(url);
            }
            entry
                .webview
                .load_url(url)
                .map_err(|error| format!("Could not continue navigation: {error}"))
        }
        "evaluateJavascript" => {
            let javascript = args_str(args, "javascript").unwrap_or("");
            let request_id = args
                .get("requestId")
                .and_then(Value::as_i64)
                .unwrap_or_default();
            let callback = entry.callback;
            entry
                .webview
                .evaluate_script_with_callback(javascript, move |result| {
                    callback.emit(json!({
                        "type": "evalResult",
                        "requestId": request_id,
                        "result": result,
                    }));
                })
                .map_err(|error| format!("Could not evaluate JavaScript: {error}"))
        }
        other => Err(format!("Unknown command \"{other}\" on desktop.")),
    }
}

#[no_mangle]
pub extern "C" fn flutter_webview_tauri_core_command(
    id: i64,
    method: *const c_char,
    args_json: *const c_char,
) -> i32 {
    guard_i32(|| {
        let Some(method) = (unsafe { read_string(method) }) else {
            set_last_error("Missing command name.");
            return -1;
        };
        let args = parse_args(unsafe { read_string(args_json) });

        // Move the entry out of the map so a callback raised while a command is
        // running cannot observe a mutable alias through the RefCell.
        let entry = VIEWS.with(|views| views.borrow_mut().remove(&id));
        let Some(mut entry) = entry else {
            set_last_error("Unknown WebView id.");
            return -1;
        };
        let result = command_impl(&mut entry, &method, &args);
        VIEWS.with(|views| {
            views.borrow_mut().insert(id, entry);
        });
        match result {
            Ok(()) => 0,
            Err(error) => {
                set_last_error(error);
                -1
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn flutter_webview_tauri_core_get_url(id: i64) -> *mut c_char {
    guard_ptr(|| {
        VIEWS.with(|views| {
            let views = views.borrow();
            let Some(entry) = views.get(&id) else {
                return std::ptr::null_mut();
            };
            match entry.webview.url() {
                Ok(url) if !url.is_empty() => alloc_string(url),
                _ => std::ptr::null_mut(),
            }
        })
    })
}

#[no_mangle]
pub extern "C" fn flutter_webview_tauri_core_get_title(id: i64) -> *mut c_char {
    guard_ptr(|| {
        VIEWS.with(|views| {
            let views = views.borrow();
            let Some(entry) = views.get(&id) else {
                return std::ptr::null_mut();
            };
            let title = entry
                .title
                .lock()
                .unwrap_or_else(|error| error.into_inner())
                .clone();
            if title.is_empty() {
                std::ptr::null_mut()
            } else {
                alloc_string(title)
            }
        })
    })
}

#[no_mangle]
pub extern "C" fn flutter_webview_tauri_core_can_go_back(id: i64) -> i32 {
    guard_i32(|| {
        VIEWS.with(|views| {
            let views = views.borrow();
            let Some(entry) = views.get(&id) else {
                return 0;
            };
            let state = entry.state.lock().unwrap_or_else(|error| error.into_inner());
            i32::from(state.index > 0)
        })
    })
}

#[no_mangle]
pub extern "C" fn flutter_webview_tauri_core_can_go_forward(id: i64) -> i32 {
    guard_i32(|| {
        VIEWS.with(|views| {
            let views = views.borrow();
            let Some(entry) = views.get(&id) else {
                return 0;
            };
            let state = entry.state.lock().unwrap_or_else(|error| error.into_inner());
            i32::from(state.index + 1 < state.history.len())
        })
    })
}

#[no_mangle]
pub extern "C" fn flutter_webview_tauri_core_last_error() -> *const c_char {
    LAST_ERROR.with(|slot| slot.borrow().as_ptr())
}

#[no_mangle]
pub extern "C" fn flutter_webview_tauri_core_destroy(id: i64) {
    let entry = VIEWS.with(|views| views.borrow_mut().remove(&id));
    drop(entry);
}

#[no_mangle]
pub extern "C" fn flutter_webview_tauri_core_destroy_all() {
    let entries: Vec<ViewEntry> = VIEWS.with(|views| views.borrow_mut().drain().map(|(_, v)| v).collect());
    drop(entries);
}

#[no_mangle]
pub extern "C" fn flutter_webview_tauri_core_free_string(value: *mut c_char) {
    if value.is_null() {
        return;
    }
    unsafe {
        drop(CString::from_raw(value));
    }
}
