import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

// Release signing: create <repo>/keystore.properties (git-ignored) with
//   storeFile=/absolute/path/to/rawboy-release.jks
//   storePassword=...
//   keyAlias=rawboy
// (shared with app-pro)
//   keyPassword=...
// Without it, assembleRelease still works but produces an unsigned APK.
val keystoreProperties = Properties().apply {
    val file = rootProject.file("keystore.properties")
    if (file.exists()) file.inputStream().use { load(it) }
}

android {
    namespace = "app.rawboy.camera"
    compileSdk {
        version = release(37) {
            minorApiLevel = 2
        }
    }
    // Needed to strip the engine's native library when packaging (unstripped it is ~9x larger).
    ndkVersion = "27.2.12479018"

    defaultConfig {
        applicationId = "app.rawboy.camera"
        minSdk = 29
        targetSdk = 36
        versionCode = providers.gradleProperty("rawboy.versionCode").get().toInt()
        versionName = providers.gradleProperty("rawboy.versionName").get()

        ndk {
            // Same ABIs as the engine, so other native dependencies don't add more.
            abiFilters += providers.gradleProperty("rawboy.abis").get().split(",")
        }
    }

    signingConfigs {
        if (!keystoreProperties.isEmpty) {
            create("release") {
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        debug {
            // Optional, off by default: e.g. rawboy.debugIdSuffix=.dev in ~/.gradle/gradle.properties installs the
            // debug build next to the Play version (its own package, data and calibration).
            val idSuffix = providers.gradleProperty("rawboy.debugIdSuffix").orNull?.trim().orEmpty()
            if (idSuffix.isNotEmpty()) {
                applicationIdSuffix = idSuffix
                versionNameSuffix = "-debug"
            }
        }
        release {
            signingConfig = signingConfigs.findByName("release")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures {
        compose = true
    }
    // The models that find people and animals for subject tracking (engine track/SubjectFinder): the camera apps' alone.
    sourceSets["main"].assets.srcDir("../engine/src/camera/assets")
    androidResources {
        // MediaPipe memory-maps the engine's models; the app that packages them must store them uncompressed.
        noCompress += listOf("tflite", "task", "onnx")
    }
}

dependencies {
    implementation(project(":engine"))
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material.icons.core)
    implementation(libs.androidx.exifinterface)
    // QR codes in the viewfinder: pure Java, no Google Play services (Apache 2.0, as the notices say).
    implementation(libs.zxing.core)
    // Settings › Save depth map › AI estimate: runs Depth Anything V2 Small (assets/models, ONNX).
    implementation(libs.onnxruntime.android)
    // Settings › Calibrate dual-pixel distances (DepthCalibrationActivity): ARCore's depth as the reference. AR Optional:
    // the app runs without Google Play Services for AR; only the calibration needs it.
    implementation(libs.arcore)
    debugImplementation(libs.androidx.compose.ui.tooling)
    // JVM unit tests (./gradlew :app-camera:testDebugUnitTest).
    testImplementation(libs.junit)
    testImplementation(libs.org.json)
}
