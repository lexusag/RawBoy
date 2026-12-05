# App-specific keep rules. MediaPipe/protobuf/Flogger rules come from :engine (consumer-rules.pro).

# Keep JNI entry points for librawboyvideo.so
-keep class app.rawboy.video.raw.RawVideoNative {
    native <methods>;
}
