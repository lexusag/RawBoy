#!/bin/sh
set -e
cd "$(dirname "$0")"
CXX="${CXX:-g++}"
"$CXX" -std=c++17 -O3 -Wall -Wextra -Werror -pthread \
    -I../../engine/src/main/cpp \
    test.cpp ../../engine/src/main/cpp/blemish.cpp ../../engine/src/main/cpp/image_ops.cpp \
    -o /tmp/rawboy_heal_test
/tmp/rawboy_heal_test
rm -f /tmp/rawboy_heal_test
