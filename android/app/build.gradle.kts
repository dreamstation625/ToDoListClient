plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

kotlin {
    // KGP 2.2 起 `android { kotlinOptions { jvmTarget = ... } }` 已废弃并
    // 直接编译报错，必须改用顶层的 compilerOptions DSL。
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_11)
    }
}

android {
    namespace = "com.dreamstation625.todolistclient"
    compileSdk = flutter.compileSdkVersion
    // 钉住 NDK 版本而不是跟 flutter.ndkVersion。
    //
    // 本机 SDK 里 28.2.13676358 是个空壳目录（没有 source.properties），
    // 而 Flutter 3.50 默认要的就是它，于是 AGP 直接 CXX1101 失败。
    // 27.0.12077973 是完整安装，本项目没有自写 native 代码，
    // NDK 只被插件用来链接系统库，降到 27 无副作用。
    ndkVersion = "27.0.12077973"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    defaultConfig {
        applicationId = "com.dreamstation625.todolistclient"
        // minSdk 钉在 23：flutter_secure_storage 的 Android 实现
        // 依赖 Keystore 的 AES-GCM（API 23 起稳定）。再低就得退回
        // 明文存储，那与「会话不能明文落盘」直接冲突。
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

flutter {
    source = "../.."
}
