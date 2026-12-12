# The Flutter tooling requires that developers have CMake 3.10 or later
# installed. You should not increase this version, as doing so will cause
# the plugin to fail to compile for some customers of the plugin.
cmake_minimum_required(VERSION 3.10)

set(PROJECT_NAME "flutter_webview_tauri_desktop")
project(${PROJECT_NAME} LANGUAGES CXX)

# This value is used when generating builds using this plugin, so it must
# not be changed.
set(PLUGIN_NAME "flutter_webview_tauri_desktop_plugin")

list(APPEND PLUGIN_SOURCES
  "tauri_webview_desktop_plugin.cc"
)

add_library(${PLUGIN_NAME} SHARED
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

find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)

target_link_libraries(${PLUGIN_NAME} PRIVATE flutter)
target_link_libraries(${PLUGIN_NAME} PRIVATE PkgConfig::GTK)

# ---------------------------------------------------------------------------
# Rust/wry core
#
# The core is built as a shared library so its own dependency graph
# (WebKitGTK, JavaScriptCore, Soup, ...) is resolved by Cargo instead of having
# to replicate every native link flag in CMake. The plugin keeps a DT_NEEDED
# entry and the library is bundled next to the Flutter executable.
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
set(RUST_CORE_LIB "${RUST_TARGET_DIR}/release/libflutter_webview_tauri_core.so")

add_custom_target(flutter_webview_tauri_core_build
  COMMAND ${CMAKE_COMMAND} -E env
          "CARGO_TARGET_DIR=${RUST_TARGET_DIR}"
          ${CARGO_EXECUTABLE} build --release
          --manifest-path "${RUST_CORE_DIR}/Cargo.toml"
  BYPRODUCTS "${RUST_CORE_LIB}"
  WORKING_DIRECTORY "${RUST_CORE_DIR}"
  COMMENT "Building the flutter_webview_tauri Rust/wry core"
  VERBATIM
)

add_library(flutter_webview_tauri_core SHARED IMPORTED)
set_target_properties(flutter_webview_tauri_core PROPERTIES
  IMPORTED_LOCATION "${RUST_CORE_LIB}"
)
add_dependencies(${PLUGIN_NAME} flutter_webview_tauri_core_build)
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter_webview_tauri_core)

set_target_properties(${PLUGIN_NAME} PROPERTIES
  INSTALL_RPATH "$ORIGIN"
  BUILD_RPATH "${RUST_TARGET_DIR}/release"
)

set(flutter_webview_tauri_desktop_bundled_libraries
  "${RUST_CORE_LIB}"
  PARENT_SCOPE
)
