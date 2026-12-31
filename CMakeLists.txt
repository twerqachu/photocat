cmake_minimum_required(VERSION 3.20)
project(CPhotoCatCore VERSION 1.0.0 LANGUAGES C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

option(PHOTOCAT_BUILD_TESTS "Build portable C11 smoke test" ON)
option(PHOTOCAT_ENABLE_METAL "Enable Apple Metal GPU backend (macOS only)" OFF)
option(PHOTOCAT_ENABLE_ONNX "Enable ONNX Runtime neural backend" OFF)
option(PHOTOCAT_ENABLE_VLM "Enable native llama.cpp VLM backend" OFF)

find_package(PkgConfig REQUIRED)
find_package(Threads REQUIRED)

pkg_check_modules(LIBRAW REQUIRED IMPORTED_TARGET libraw_r)
pkg_check_modules(LCMS2 REQUIRED IMPORTED_TARGET lcms2)
pkg_check_modules(LIBPNG REQUIRED IMPORTED_TARGET libpng)
pkg_check_modules(LIBTIFF REQUIRED IMPORTED_TARGET libtiff-4)
pkg_check_modules(LIBJPEG REQUIRED IMPORTED_TARGET libjpeg)
pkg_check_modules(LIBWEBP REQUIRED IMPORTED_TARGET libwebp)
pkg_check_modules(LIBWEBPMUX REQUIRED IMPORTED_TARGET libwebpmux)
pkg_check_modules(SQLITE3 REQUIRED IMPORTED_TARGET sqlite3)
pkg_check_modules(ZLIB REQUIRED IMPORTED_TARGET zlib)
pkg_check_modules(LIBHEIF QUIET IMPORTED_TARGET libheif)

set(PHOTOCAT_CORE_SOURCES
    Sources/CPhotoCatCore/pc_auto_layers.c
    Sources/CPhotoCatCore/pc_catalog.c
    Sources/CPhotoCatCore/pc_demosaic.c
    Sources/CPhotoCatCore/pc_placement.c
    Sources/CPhotoCatCore/pc_image.c
    Sources/CPhotoCatCore/pc_io_formats.c
    Sources/CPhotoCatCore/pc_io_raw.c
    Sources/CPhotoCatCore/pc_json.c
    Sources/CPhotoCatCore/pc_lens.c
    Sources/CPhotoCatCore/pc_lut.c
    Sources/CPhotoCatCore/pc_masks.c
    Sources/CPhotoCatCore/pc_pipeline.c
    Sources/CPhotoCatCore/pc_portrait.c
    Sources/CPhotoCatCore/pc_threadpool.c
    Sources/CPhotoCatCore/pc_xmp.c
)

if(NOT PHOTOCAT_ENABLE_METAL)
    list(APPEND PHOTOCAT_CORE_SOURCES Sources/CPhotoCatCore/portable/pc_gpu_stub.c)
endif()

if(NOT PHOTOCAT_ENABLE_ONNX)
    list(APPEND PHOTOCAT_CORE_SOURCES Sources/CPhotoCatCore/portable/pc_ai_stub.c)
endif()

if(NOT PHOTOCAT_ENABLE_VLM)
    list(APPEND PHOTOCAT_CORE_SOURCES Sources/CPhotoCatCore/portable/pc_vlm_stub.c)
endif()

add_library(photocat_core STATIC ${PHOTOCAT_CORE_SOURCES})
target_include_directories(photocat_core PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/Sources/CPhotoCatCore/include
    ${CMAKE_CURRENT_SOURCE_DIR}/Sources/CPhotoCatCore
)

if(NOT MSVC)
    target_compile_options(photocat_core PRIVATE
        -O3 -fno-math-errno -fno-trapping-math
        -Wall -Wextra -Wno-unused-parameter
    )
endif()

target_link_libraries(photocat_core PUBLIC
    PkgConfig::LIBRAW
    PkgConfig::LCMS2
    PkgConfig::LIBPNG
    PkgConfig::LIBTIFF
    PkgConfig::LIBJPEG
    PkgConfig::LIBWEBP
    PkgConfig::LIBWEBPMUX
    PkgConfig::SQLITE3
    PkgConfig::ZLIB
    Threads::Threads
)

if(WIN32)
    find_library(DL_LIBRARY NAMES dl libdl REQUIRED)
    target_link_libraries(photocat_core PUBLIC ${DL_LIBRARY})
else()
    target_link_libraries(photocat_core PUBLIC ${CMAKE_DL_LIBS})
endif()

if(LIBHEIF_FOUND)
    target_include_directories(photocat_core PRIVATE ${LIBHEIF_INCLUDE_DIRS})
else()
    target_compile_definitions(photocat_core PRIVATE PC_NO_LIBHEIF=1)
endif()

if(UNIX)
    target_link_libraries(photocat_core PUBLIC m)
endif()

if(APPLE)
    target_link_libraries(photocat_core PUBLIC
        "-framework CoreFoundation"
        "-framework CoreGraphics"
        "-framework ImageIO"
    )
endif()

if(PHOTOCAT_BUILD_TESTS)
    enable_testing()
    add_executable(photocat_core_smoke Tests/CPhotoCatCoreSmoke/smoke_main.c)
    target_link_libraries(photocat_core_smoke PRIVATE photocat_core)
    add_test(NAME photocat_core_smoke COMMAND photocat_core_smoke)
endif()
