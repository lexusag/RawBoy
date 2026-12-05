cmake_minimum_required(VERSION 3.22.1)
project(rawboyvideo LANGUAGES CXX)

add_library(rawboyvideo SHARED
    raw_video_writer.cpp
    raw_video_reader.cpp
    raw_video_jni.cpp
)

target_compile_features(rawboyvideo PRIVATE cxx_std_17)
target_compile_options(rawboyvideo PRIVATE -O3 -Wall -Wextra)

# 16 KB page-size alignment for Android 15+ devices (Pixel 9 Pro) and Google Play.
target_link_options(rawboyvideo PRIVATE -Wl,-z,max-page-size=16384)

find_library(log-lib log)
target_link_libraries(rawboyvideo PRIVATE ${log-lib})
