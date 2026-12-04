allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

// 消除子项目（插件）内部 Java / Kotlin 编译目标不一致。
//
// 起因：不同插件对 JVM 目标的声明各不相同——file_picker 只写 Kotlin 1.8，
// shared_preferences_android 是 Java 17 配 Kotlin 11，AGP 9 又把基础目标
// 提到 11。任意一处不一致，Gradle 就拒绝构建：
//   Inconsistent JVM-target compatibility detected for tasks
//   'compileReleaseJavaWithJavac' (17) and 'compileReleaseKotlin' (11)
//
// 解法不是把所有模块都压到同一个值（试过 11：file_picker 好了，
// shared_preferences 又因它自己要 17 而失败）。正确做法是**让 Kotlin 跟随
// 各模块自己的 Java 目标**：每个模块保留它声明的 Java 版本，Kotlin 对齐过去，
// 内部就一致了。本项目自己的代码在 app 模块里显式声明 11，不受影响。
//
// 用 configureEach 而不是 afterEvaluate：上面的 evaluationDependsOn(":app")
// 会让子项目提前求值，再挂 afterEvaluate 会报
// "Cannot run Project.afterEvaluate(Action) when the project is already evaluated"。
// configureEach 是惰性的，任务一注册就生效，不关心求值顺序。
subprojects {
    tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinCompile>().configureEach {
        compilerOptions {
            // 取本模块 Java 编译任务的 sourceCompatibility 作为 Kotlin 目标；
            // 拿不到时退回 11（AGP 9 的默认水平）。
            val javaTarget = project.tasks
                .withType<JavaCompile>()
                .firstOrNull()
                ?.sourceCompatibility
                ?.let { org.jetbrains.kotlin.gradle.dsl.JvmTarget.fromTarget(it) }
                ?: org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_11
            jvmTarget.set(javaTarget)
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
