#!/bin/bash
# 构建 macOS 侧的 JS 宿主链路测试台（见 tools/jshost_test.cpp 头部说明）
#
# 用法：bash harmony-archive/docs/tools/build_jshost_test.sh
# 产物：harmony-archive/build/jshost_test（已被 .gitignore 忽略）
set -e

# ★鸿蒙工程已归档到 harmony-archive/：PROJ_DIR 指向仓库根（entry/ 在 harmony-archive/entry）
PROJ_DIR="$(cd "$(dirname "$0")/../../.." && pwd)"
QJS="$PROJ_DIR/harmony-archive/entry/src/main/cpp/thirdparty/quickjs"
OBJ="$PROJ_DIR/harmony-archive/build/jshost_obj"
OUT="$PROJ_DIR/harmony-archive/build/jshost_test"

mkdir -p "$OBJ"

C_FLAGS=(-O1 -g -fPIC -D_GNU_SOURCE -DCONFIG_BIGNUM -DCONFIG_VERSION='"2024-01-13"'
         -Wno-unused-parameter -Wno-sign-compare -Wno-unused-variable -Wno-unused-but-set-variable)
CXX_FLAGS=(-std=c++17 "${C_FLAGS[@]}")

# QuickJS 是 C 源码：必须用 clang（clang++ 会按 C++ 编译，报一堆类型错误）
for f in quickjs libregexp libunicode cutils libbf; do
  clang "${C_FLAGS[@]}" -I"$QJS" -c "$QJS/$f.c" -o "$OBJ/$f.o"
done

clang++ "${CXX_FLAGS[@]}" -I"$QJS" -I"$PROJ_DIR/harmony-archive/entry/src/main/cpp/napi" \
  -c "$PROJ_DIR/harmony-archive/docs/tools/jshost_test.cpp" -o "$OBJ/jshost_test.o"

clang++ -o "$OUT" "$OBJ"/*.o -lm -lpthread

echo "==> $OUT"
