cmake_minimum_required(VERSION 3.4.1)
project(tvbox_jspider)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(QJS_DIR  ${CMAKE_CURRENT_SOURCE_DIR}/thirdparty/quickjs)
set(NAPI_DIR ${CMAKE_CURRENT_SOURCE_DIR}/napi)

include_directories(${QJS_DIR} ${NAPI_DIR})

# QuickJS 本体（不含 quickjs-libc：std/os 模块在 HarmonyOS 上无用，宿主能力由本模块自建）
add_library(jspider SHARED
    ${QJS_DIR}/quickjs.c
    ${QJS_DIR}/libregexp.c
    ${QJS_DIR}/libunicode.c
    ${QJS_DIR}/cutils.c
    ${QJS_DIR}/libbf.c
    ${NAPI_DIR}/js_engine.cpp
    ${NAPI_DIR}/napi_init.cpp
)

target_compile_definitions(jspider PRIVATE
    CONFIG_VERSION="2024-01-13"
    CONFIG_BIGNUM
    _GNU_SOURCE
)

# QuickJS 第三方代码在 clang 下的告警静音（不影响本工程自有代码）
target_compile_options(jspider PRIVATE
    -Wno-unused-parameter
    -Wno-sign-compare
    -Wno-unused-variable
    -Wno-unused-but-set-variable
    -Wno-implicit-function-declaration
    -Wno-microsoft-anon-tag
)

target_link_libraries(jspider PUBLIC libace_napi.z.so libhilog_ndk.z.so)
