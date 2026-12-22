# RawBoy Desktop for Windows: the engine's native C++ code as two DLLs (plus a host hash harness).
# Sources are used in place from engine/src/main/cpp and ios/native (the C API headers/wrappers).
#   rawboy_native.dll  LibRaw (+ Adobe DNG SDK when present), display sources, lens opcodes, noise, blemish/heal, Packer
#   rawboy_jpeg.dll    jpegli (export encoder + rb_jpeg_decode for rawboy_native) and export band operations
# Two DLLs, as on Android and macOS/iOS: jpegli and the DNG SDK's libjxl bundle different Highway versions.
# Export only `rb_*` (__declspec(dllexport) on Windows; exports.version on Linux).
cmake_minimum_required(VERSION 3.22.1)

# The DLLs bring the Visual C++ runtime with them (a new Windows has none), but share Windows' own C runtime, so that memory one
# of them allocates can be freed by the other. The policy makes the fetched projects follow too.
set(CMAKE_POLICY_DEFAULT_CMP0091 NEW)
set(CMAKE_MSVC_RUNTIME_LIBRARY MultiThreaded)

project(rawboy_windows_native LANGUAGES C CXX)

if(MSVC)
    add_link_options(/NODEFAULTLIB:libucrt.lib /DEFAULTLIB:ucrt.lib)
endif()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

include(FetchContent)

# CMake 4 (the Windows runners, current Homebrew) refuses cmake_minimum_required below 3.5, which libjxl's bundled
# dependencies (brotli, ...) still declare. Those trees are fetched read-only, so raise the floor here instead.
if(NOT DEFINED CMAKE_POLICY_VERSION_MINIMUM)
    set(CMAKE_POLICY_VERSION_MINIMUM 3.5)
endif()

set(ENGINE_CPP "${CMAKE_CURRENT_SOURCE_DIR}/../../engine/src/main/cpp")
set(IOS_NATIVE "${CMAKE_CURRENT_SOURCE_DIR}/../../ios/native")

# --- Compiler & ISA flags: clang-cl -O3, x64 baseline SSE4.2 (AVX2 off by default; Highway runtime-dispatches) ---
string(TOLOWER "${CMAKE_SYSTEM_PROCESSOR}" RAWBOY_ARCH_LOWER)
if(RAWBOY_ARCH_LOWER MATCHES "^(amd64|x86_64|x64)$")
    set(RAWBOY_IS_X64 ON)
else()
    set(RAWBOY_IS_X64 OFF)
endif()

if(MSVC)
    if(CMAKE_CXX_COMPILER_ID MATCHES "Clang")
        set(RAWBOY_OPT_FLAGS /clang:-O3)
        if(RAWBOY_IS_X64)
            list(APPEND RAWBOY_OPT_FLAGS /clang:-msse4.2)
        endif()
        set(RAWBOY_WARN_FLAGS /W3)
        set(RAWBOY_NOWARN_FLAGS /w)
    else()
        set(RAWBOY_OPT_FLAGS /O2)
        set(RAWBOY_WARN_FLAGS /W3)
        set(RAWBOY_NOWARN_FLAGS /w)
    endif()
    set(RAWBOY_EXC_FLAGS /EHsc)
    set(RAWBOY_VIS_FLAGS "")
else()
    set(RAWBOY_OPT_FLAGS -O3)
    if(RAWBOY_IS_X64)
        list(APPEND RAWBOY_OPT_FLAGS -msse4.2)
    endif()
    set(RAWBOY_WARN_FLAGS -Wall)
    set(RAWBOY_NOWARN_FLAGS -w)
    set(RAWBOY_EXC_FLAGS "")
    set(RAWBOY_VIS_FLAGS -fvisibility=hidden)
endif()

# --- zlib: Windows has no system libz; fetch zlib 1.3.1 (Zlib licence) and expose target `z` ---
if(WIN32)
    set(RAWBOY_ZLIB_VERSION "1.3.1" CACHE STRING "zlib release tag")
    FetchContent_Declare(
        zlib
        URL https://github.com/madler/zlib/releases/download/v${RAWBOY_ZLIB_VERSION}/zlib-${RAWBOY_ZLIB_VERSION}.tar.gz
        URL_HASH SHA256=9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23
    )
    set(ZLIB_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
    set(SKIP_INSTALL_ALL ON CACHE BOOL "" FORCE)
    FetchContent_MakeAvailable(zlib)
    target_compile_options(zlibstatic PRIVATE ${RAWBOY_NOWARN_FLAGS} ${RAWBOY_OPT_FLAGS})
    add_library(z INTERFACE)
    target_link_libraries(z INTERFACE zlibstatic)
    target_include_directories(z INTERFACE "${zlib_SOURCE_DIR}" "${zlib_BINARY_DIR}")
endif()

# --- LibRaw 0.21.3 (unmodified, CDDL; parallelised via libraw_parallel.cpp across all logical cores) ---
set(RAWBOY_LIBRAW_VERSION "0.21.3" CACHE STRING "LibRaw release tag")
FetchContent_Declare(
    libraw
    URL https://github.com/LibRaw/LibRaw/archive/refs/tags/${RAWBOY_LIBRAW_VERSION}.tar.gz
    URL_HASH SHA256=dc3d8b54e333d9d5441336049db255d14b27f19bd326a306cf5aea866806780a
)
FetchContent_MakeAvailable(libraw)
file(GLOB_RECURSE LIBRAW_SOURCES CONFIGURE_DEPENDS "${libraw_SOURCE_DIR}/src/*.cpp")
list(FILTER LIBRAW_SOURCES EXCLUDE REGEX ".*_ph\\.cpp$")
add_library(libraw_static STATIC ${LIBRAW_SOURCES})
target_include_directories(libraw_static PUBLIC "${libraw_SOURCE_DIR}")
target_compile_definitions(libraw_static PUBLIC LIBRAW_NODLL USE_ZLIB)
target_compile_definitions(libraw_static PRIVATE LIBRAW_OWN_SWAB)
if(WIN32)
    target_compile_definitions(libraw_static PUBLIC NOMINMAX _CRT_SECURE_NO_WARNINGS)
endif()
target_compile_options(libraw_static PRIVATE ${RAWBOY_NOWARN_FLAGS} ${RAWBOY_OPT_FLAGS} ${RAWBOY_EXC_FLAGS})
target_link_libraries(libraw_static PUBLIC z)
if(WIN32)
    target_link_libraries(libraw_static PUBLIC ws2_32)
endif()

# --- jpegli: separate DLL because libjxl (DNG SDK) bundles a different Highway version ---
include("${ENGINE_CPP}/jpegli.cmake")

add_library(rawboy_jpeg SHARED
    ${IOS_NATIVE}/rawboy_jpeg.cpp
    ${ENGINE_CPP}/jpeg_decode.cpp)
target_include_directories(rawboy_jpeg PRIVATE "${ENGINE_CPP}" "${IOS_NATIVE}")
target_compile_definitions(rawboy_jpeg PRIVATE RAWBOY_JPEG_EXPORTS RAWBOY_MAX_THREADS=0)
if(WIN32)
    target_compile_definitions(rawboy_jpeg PRIVATE NOMINMAX _CRT_SECURE_NO_WARNINGS)
endif()
target_compile_options(rawboy_jpeg PRIVATE ${RAWBOY_OPT_FLAGS} ${RAWBOY_WARN_FLAGS} ${RAWBOY_EXC_FLAGS} ${RAWBOY_VIS_FLAGS})
target_link_libraries(rawboy_jpeg PRIVATE rawboy_jpegli)
if(NOT WIN32 AND NOT APPLE)
    target_link_options(rawboy_jpeg PRIVATE "-Wl,--version-script=${CMAKE_CURRENT_SOURCE_DIR}/exports.version")
endif()
set_target_properties(rawboy_jpeg PROPERTIES PREFIX "" OUTPUT_NAME "rawboy_jpeg")

# --- Adobe DNG SDK (optional; fetched in CI via tools/ci/fetch-dng-sdk.sh) ---
set(RAWBOY_DNG_SDK_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../third_party/dng_sdk"
    CACHE PATH "Adobe DNG SDK root (directory containing dng_sdk/source)")
option(RAWBOY_USE_DNG_SDK "Build with the Adobe DNG SDK when it is present" ON)
set(RAWBOY_WITH_DNG_SDK 0)
if(RAWBOY_USE_DNG_SDK AND EXISTS "${RAWBOY_DNG_SDK_ROOT}/dng_sdk/source/dng_host.cpp")
    message(STATUS "RawBoy Windows native: building with Adobe DNG SDK from ${RAWBOY_DNG_SDK_ROOT}")
    set(RAWBOY_WITH_DNG_SDK 1)
    if(WIN32)
        set(RAWBOY_DNG_PLATFORM qWinOS=1)
    else()
        set(RAWBOY_DNG_PLATFORM qLinux=1)
    endif()
    if(MSVC)
        # x64 and ARM64 MSVC/clang-cl always have lock-free 8- and 64-bit atomics and have no libatomic;
        # the DNG SDK's bundled libjxl forces CMAKE_CXX_STANDARD 11 right before FindAtomics, which fails
        # try_compile under clang-cl + MSVC STL.
        set(ATOMICS_LOCK_FREE_INSTRUCTIONS ON CACHE INTERNAL "lock-free atomics on x64/ARM64 MSVC")
    endif()
    include("${ENGINE_CPP}/dng_sdk.cmake")
    if(WIN32)
        # libjxl compiles the objects of its static library with dllexport, which would re-export its API from our DLL.
        foreach(jxl_objects jxl_dec-obj jxl_enc-obj)
            if(TARGET ${jxl_objects})
                target_compile_definitions(${jxl_objects} PRIVATE JXL_STATIC_DEFINE)
            endif()
        endforeach()
    endif()
    if(MSVC AND TARGET skcms-obj)
        # Clang 22 dropped __builtin_ia32_vcvtph2ps256, which the bundled skcms' AVX2 variant calls. The SDK stays
        # unpatched, so build only skcms' baseline (SSE/NEON) code; it converts ICC colours, not raw pixels.
        target_compile_definitions(skcms-obj PRIVATE SKCMS_NO_RUNTIME_CPU_DETECTION)
    endif()
endif()

# --- rawboy_native: decoders, lens opcodes, noise, blemish/heal, display sources, Packer ---
set(NATIVE_SOURCES
    ${IOS_NATIVE}/rawboy_native.cpp
    ${ENGINE_CPP}/blemish.cpp
    ${ENGINE_CPP}/burst_merge.cpp
    ${ENGINE_CPP}/decode.cpp
    ${ENGINE_CPP}/decoder_libraw.cpp
    ${ENGINE_CPP}/libraw_parallel.cpp
    ${ENGINE_CPP}/decoder_display.cpp
    ${ENGINE_CPP}/display_inverse.cpp
    ${ENGINE_CPP}/display_profile.cpp
    ${ENGINE_CPP}/exif_reader.cpp
    ${ENGINE_CPP}/image_ops.cpp
    ${ENGINE_CPP}/lens_opcodes.cpp
    ${ENGINE_CPP}/noise.cpp
    ${ENGINE_CPP}/orientation.cpp)

if(RAWBOY_WITH_DNG_SDK)
    list(APPEND NATIVE_SOURCES
        ${ENGINE_CPP}/decoder_dng.cpp
        ${ENGINE_CPP}/dng_transcode.cpp
        ${ENGINE_CPP}/dng_cfa_write.cpp
        ${ENGINE_CPP}/dng_linear_write.cpp
        ${IOS_NATIVE}/rawboy_pack.cpp
        ${IOS_NATIVE}/rawboy_jxl.cpp
        ${ENGINE_CPP}/jxl_preview.cpp
        ${ENGINE_CPP}/dng_pack.cpp
        ${ENGINE_CPP}/camera_lens_data.cpp)
endif()

add_library(rawboy_native SHARED ${NATIVE_SOURCES})
target_include_directories(rawboy_native PRIVATE "${ENGINE_CPP}" "${IOS_NATIVE}")
target_compile_definitions(rawboy_native PRIVATE
    RAWBOY_WITH_DNG_SDK=${RAWBOY_WITH_DNG_SDK}
    RAWBOY_NATIVE_EXPORTS
    RAWBOY_MAX_THREADS=0)
if(WIN32)
    target_compile_definitions(rawboy_native PRIVATE NOMINMAX _CRT_SECURE_NO_WARNINGS)
endif()
target_compile_options(rawboy_native PRIVATE ${RAWBOY_OPT_FLAGS} ${RAWBOY_WARN_FLAGS} ${RAWBOY_EXC_FLAGS} ${RAWBOY_VIS_FLAGS})
target_link_libraries(rawboy_native PRIVATE libraw_static rawboy_jpeg)
if(RAWBOY_WITH_DNG_SDK)
    target_link_libraries(rawboy_native PRIVATE dng_sdk)
endif()
if(NOT WIN32 AND NOT APPLE)
    target_link_options(rawboy_native PRIVATE "-Wl,--version-script=${CMAKE_CURRENT_SOURCE_DIR}/exports.version")
endif()
set_target_properties(rawboy_native PROPERTIES PREFIX "" OUTPUT_NAME "rawboy_native")

# --- Host decode & hash harness (WN.1 verification) ---
option(RAWBOY_BUILD_HARNESS "Build the decode/hash host harness" ON)
if(RAWBOY_BUILD_HARNESS)
    add_executable(rawboy_harness harness/main.cpp)
    target_include_directories(rawboy_harness PRIVATE "${IOS_NATIVE}")
    if(WIN32)
        target_compile_definitions(rawboy_harness PRIVATE NOMINMAX _CRT_SECURE_NO_WARNINGS)
    endif()
    target_compile_options(rawboy_harness PRIVATE ${RAWBOY_OPT_FLAGS} ${RAWBOY_WARN_FLAGS} ${RAWBOY_EXC_FLAGS})
    target_link_libraries(rawboy_harness PRIVATE rawboy_native rawboy_jpeg)
    if(WIN32)
        target_link_libraries(rawboy_harness PRIVATE psapi)
    endif()
    if(NOT WIN32 AND NOT APPLE)
        set_target_properties(rawboy_harness PROPERTIES BUILD_RPATH "$ORIGIN")
    endif()
endif()
