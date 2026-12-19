#!/bin/sh
# Host test for engine/src/main/cpp/clip_plateau.h (no LibRaw needed).
set -e
cd "$(dirname "$0")"
clang++ -O1 -std=c++17 -I ../../engine/src/main/cpp test.cpp -o /tmp/clip_plateau_test && /tmp/clip_plateau_test
