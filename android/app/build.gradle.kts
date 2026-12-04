import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 读取发布签名配置。
//
// key.properties 不入库（含密码），仓库里只有 .example 模板。
// 文件不存在时返回空，构建会退回 debug 签名并给出警告——
// 这样没有 keystore 的机器（比如 CI 上只跑测试）仍然能构建，
// 但产出的包不能用于发布。静默用 debug 签名发布是最坏的情况：
// 装得上、能运行，只是升级时签名不一致，用户必须卸载重装。
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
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
    // 钉住 37：flutter_local_notifications 要求依赖方编译到 API 37+，
    // 而 Flutter 3.50 默认给的是 36。本机已装 android-37.0。
    compileSdk = 37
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
        // flutter_local_notifications 用了 java.time，而 API 26 以下没有。
        // 不开 desugar 时 AAR 元数据检查直接拒绝构建；开了之后这些 API
        // 由库自带实现，能在 minSdk 23 上跑。
        isCoreLibraryDesugaringEnabled = true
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

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                // rootProject.file 而不是 file：storeFile 是相对 android/ 写的，
                // 而 file() 在 app 模块里会相对 app/ 解析，指到 android/app/ 去。
                storeFile = rootProject.file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            if (hasReleaseKeystore) {
                signingConfig = signingConfigs.getByName("release")
            } else {
                // 没有 keystore 时退回 debug 签名，并明确警告。
                logger.warn(
                    "⚠️ 未找到 android/key.properties，release 包将使用 debug 签名，" +
                    "不能用于发布。请参照 key.properties.example 配置。"
                )
                signingConfig = signingConfigs.getByName("debug")
            }
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    // core library desugaring 的实现库。flutter_local_notifications 用了
    // java.time，API 26 以下没有这些类，靠它补上。
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
    // 显式声明：MainActivity 用 ActivityCompat/ContextCompat 申请日历权限。
    // Flutter embedding 会间接把它带进来，但依赖别人的间接依赖等于把
    // 「哪天插件换了实现」变成一次构建错误，不如自己写清楚。
    implementation("androidx.core:core:1.13.1")
}
