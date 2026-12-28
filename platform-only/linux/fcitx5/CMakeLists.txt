cmake_minimum_required(VERSION 3.16)
project(lingxi-fcitx5 VERSION 26.12.28 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

include(GNUInstallDirs)
enable_testing()

set(LINGXI_REPO "${CMAKE_CURRENT_SOURCE_DIR}/../../..")
set(LINGXI_WARNINGS -Wall -Wextra -Wpedantic -Werror)

# Pure host logic (key mapping, voice protocol, paths) builds and tests on any platform.
add_executable(lingxi-unit-tests test/unit_tests.cpp)
target_include_directories(lingxi-unit-tests PRIVATE src)
target_compile_options(lingxi-unit-tests PRIVATE ${LINGXI_WARNINGS})
add_test(NAME unit COMMAND lingxi-unit-tests)

find_package(Fcitx5Core 5.1 QUIET)
if(NOT Fcitx5Core_FOUND)
    message(STATUS "Fcitx5Core not found: building unit tests only")
    return()
endif()
find_package(Threads REQUIRED)

# .cargo/config.toml at the repository root puts cargo's output under core/target.
set(LINGXI_CORE_LIB "${LINGXI_REPO}/core/target/release/libffi.a" CACHE FILEPATH
    "Lingxi core static library, from `cargo build --release -p ffi` at the repository root")
if(NOT EXISTS "${LINGXI_CORE_LIB}")
    message(FATAL_ERROR "Missing ${LINGXI_CORE_LIB}; run `cargo build --release -p ffi` first")
endif()
set(LINGXI_VOICE_HELPER "${CMAKE_INSTALL_FULL_LIBEXECDIR}/lingxi-voice" CACHE STRING
    "Default lingxi-voice helper; a bare name is looked up on PATH")

set(LINGXI_DICT_COMMAND "${CMAKE_INSTALL_FULL_BINDIR}/lingxi-dict" CACHE STRING
    "Default lingxi-dict command; a bare name is looked up on PATH")

add_library(lingxi MODULE src/dictionary_command.cpp src/engine.cpp src/voice_client.cpp)
set_target_properties(lingxi PROPERTIES PREFIX "")
target_include_directories(lingxi PRIVATE src "${LINGXI_REPO}/core/crates/ffi/include")
target_compile_options(lingxi PRIVATE ${LINGXI_WARNINGS})
target_compile_definitions(lingxi PRIVATE LINGXI_VOICE_HELPER_DEFAULT="${LINGXI_VOICE_HELPER}"
    LINGXI_DICT_COMMAND_DEFAULT="${LINGXI_DICT_COMMAND}")
# The core is linked by path: the system also has a libffi. Its Rust symbols stay private to
# this module so they cannot collide with other addons loaded into the same fcitx5 process.
target_link_libraries(lingxi PRIVATE Fcitx5::Core Fcitx5::Config "${LINGXI_CORE_LIB}"
    Threads::Threads ${CMAKE_DL_LIBS} m)
target_link_options(lingxi PRIVATE -Wl,--exclude-libs,ALL -Wl,--no-undefined)

configure_file(data/lingxi-addon.conf.in "${CMAKE_CURRENT_BINARY_DIR}/lingxi-addon.conf" @ONLY)
install(TARGETS lingxi DESTINATION "${FCITX_INSTALL_ADDONDIR}")
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/lingxi-addon.conf" RENAME lingxi.conf
    DESTINATION "${FCITX_INSTALL_PKGDATADIR}/addon")
install(FILES data/lingxi.conf DESTINATION "${FCITX_INSTALL_PKGDATADIR}/inputmethod")
