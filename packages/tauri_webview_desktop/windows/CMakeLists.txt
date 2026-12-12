# The Flutter tooling requires that developers have a version of Visual Studio
# installed that includes CMake 3.14 or later. You should not increase this
# version, as doing so will cause the plugin to fail to compile for some
# customers of the plugin.
cmake_minimum_required(VERSION 3.14)

set(PROJECT_NAME "flutter_webview_tauri_desktop")
project(${PROJECT_NAME} LANGUAGES CXX)

cmake_policy(VERSION 3.14...3.25)

set(PLUGIN_NAME "flutter_webview_tauri_desktop_plugin")

list(APPEND PLUGIN_SOURCES
  "tauri_webview_desktop_plugin.cpp"
  "tauri_webview_desktop_plugin.h"
)

add_library(${PLUGIN_NAME} SHARED
  "include/flutter_webview_tauri_desktop/tauri_webview_desktop_plugin_c_api.h"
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
get_filename_component(RUST_CORE_DIR "${RUST_CORE_DIR}" REALPATH)
# Build the Rust core inside the CMake build tree instead of the plugin source
# directory: keeps the package read-only and avoids very long paths on Windows
# (MSVC's linker rejects the auto-generated .natvis path above MAX_PATH).
set(RUST_TARGET_DIR "${CMAKE_BINARY_DIR}/rust_core")
set(RUST_CORE_DLL "${RUST_TARGET_DIR}/release/flutter_webview_tauri_core.dll")
set(RUST_CORE_IMPLIB "${RUST_TARGET_DIR}/release/flutter_webview_tauri_core.dll.lib")

add_custom_target(flutter_webview_tauri_core_build
  COMMAND ${CMAKE_COMMAND} -E env
          "CARGO_TARGET_DIR=${RUST_TARGET_DIR}"
          ${CARGO_EXECUTABLE} build --release
          --manifest-path "${RUST_CORE_DIR}/Cargo.toml"
  BYPRODUCTS "${RUST_CORE_DLL}" "${RUST_CORE_IMPLIB}"
  WORKING_DIRECTORY "${RUST_CORE_DIR}"
  COMMENT "Building the flutter_webview_tauri Rust/wry core"
  VERBATIM
)

add_library(flutter_webview_tauri_core SHARED IMPORTED)
set_target_properties(flutter_webview_tauri_core PROPERTIES
  IMPORTED_LOCATION "${RUST_CORE_DLL}"
  IMPORTED_IMPLIB "${RUST_CORE_IMPLIB}"
)
add_dependencies(${PLUGIN_NAME} flutter_webview_tauri_core_build)
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter_webview_tauri_core)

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

set(flutter_webview_tauri_desktop_bundled_libraries
  "${RUST_CORE_DLL}"
  "${WEBVIEW2_DLL}"
  PARENT_SCOPE
)
