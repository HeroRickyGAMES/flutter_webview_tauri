# The Flutter tooling requires that developers have a version of Visual Studio
# installed that includes CMake 3.14 or later. You should not increase this
# version, as doing so will cause the plugin to fail to compile for some
# customers of the plugin.
cmake_minimum_required(VERSION 3.14)

set(PROJECT_NAME "tauri_webview_desktop")
project(${PROJECT_NAME} LANGUAGES CXX)

cmake_policy(VERSION 3.14...3.25)

set(PLUGIN_NAME "tauri_webview_desktop_plugin")

list(APPEND PLUGIN_SOURCES
  "tauri_webview_desktop_plugin.cpp"
  "tauri_webview_desktop_plugin.h"
)

add_library(${PLUGIN_NAME} SHARED
  "include/tauri_webview_desktop/tauri_webview_desktop_plugin_c_api.h"
  "tauri_webview_desktop_plugin_c_api.cpp"
  ${PLUGIN_SOURCES}
)

apply_standard_settings(${PLUGIN_NAME})

set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)

target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(${PLUGIN_NAME} PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}/../native/include")

target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin)

# ---------------------------------------------------------------------------
# Rust/wry core
#
# The core is a CDylib. Cargo resolves WebView2, windows-rs and the rest of
# the Rust dependency graph. CMake only links the import library and bundles
# the DLL next to the application.
# ---------------------------------------------------------------------------
find_program(CARGO_EXECUTABLE cargo)
if(NOT CARGO_EXECUTABLE)
  message(FATAL_ERROR "cargo was not found. Install Rust 1.77 or newer and add it to PATH.")
endif()

set(RUST_CORE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../native")
set(RUST_TARGET_DIR "${RUST_CORE_DIR}/target")
set(RUST_CORE_DLL "${RUST_TARGET_DIR}/release/tauri_webview_core.dll")
set(RUST_CORE_IMPLIB "${RUST_TARGET_DIR}/release/tauri_webview_core.dll.lib")

add_custom_target(tauri_webview_core_build
  COMMAND ${CMAKE_COMMAND} -E env
          "CARGO_TARGET_DIR=${RUST_TARGET_DIR}"
          ${CARGO_EXECUTABLE} build --release
          --manifest-path "${RUST_CORE_DIR}/Cargo.toml"
  WORKING_DIRECTORY "${RUST_CORE_DIR}"
  COMMENT "Building the tauri_webview Rust/wry core"
  VERBATIM
)

add_library(tauri_webview_core SHARED IMPORTED)
set_target_properties(tauri_webview_core PROPERTIES
  IMPORTED_LOCATION "${RUST_CORE_DLL}"
  IMPORTED_IMPLIB "${RUST_CORE_IMPLIB}"
)
add_dependencies(${PLUGIN_NAME} tauri_webview_core_build)
target_link_libraries(${PLUGIN_NAME} PRIVATE tauri_webview_core)

# WebView2 loader. The DLL must sit next to the executable at runtime.
if(CMAKE_SIZEOF_VOID_P EQUAL 8)
  if(CMAKE_SYSTEM_PROCESSOR MATCHES "ARM64|arm64|aarch64")
    set(WEBVIEW2_ARCH "arm64")
  else()
    set(WEBVIEW2_ARCH "x64")
  endif()
else()
  set(WEBVIEW2_ARCH "x86")
endif()

set(WEBVIEW2_DLL
  "${CMAKE_CURRENT_SOURCE_DIR}/webview2/${WEBVIEW2_ARCH}/WebView2Loader.dll")

set(tauri_webview_bundled_libraries
  "${RUST_CORE_DLL}"
  "${WEBVIEW2_DLL}"
  PARENT_SCOPE
)
