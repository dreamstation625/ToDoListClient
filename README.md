# ToDoListClient

连接自建 [ToDoListCloud](../ToDoListCloud) 实例的客户端。Flutter 单工程，覆盖 Android 与 Windows，
业务规则以服务端为准。

设计范围与阶段划分见 [docs/开发文档.md](docs/开发文档.md)。

## 快速开始

```bash
flutter pub get
flutter analyze
flutter test
```

运行：

```bash
flutter devices                    # 先看有哪些目标
flutter run -d windows             # 桌面
flutter run -d <设备ID>            # Android 真机或模拟器
```

APK：

```bash
flutter build apk --debug          # 调试包，可直接 adb install
flutter build apk --release        # 发布包（读 android/key.properties 用项目发布密钥签名）
```

## 连接实例

首屏输入服务地址，含协议与端口：

- 局域网：`http://192.168.1.10:8081`
- 公网 HTTPS：`https://todo.example.com`
- 反代子路径：`https://example.com/todo`

地址会归一化后保存（补协议、去尾斜杠、保留子路径），同一实例的不同写法不会产生两份会话。

## 本机环境要求与已知坑

| 项 | 要求 | 本机踩到的坑 |
| --- | --- | --- |
| Flutter | **3.50.1 / Dart 3.14.0** | SDK 在 `E:\Software\flutter`，未加进系统 PATH |
| Android SDK | 已装 platform-tools、build-tools、NDK | `cmdline-tools` 缺失，`flutter doctor` 会报缺组件；不影响构建 |
| JDK | **21** | Android Studio 自带的旧 jbr 缺 `lib/jvm.cfg`；2026 版 jbr 是 JDK 25，Gradle 不认。本机用 `flutter config --jdk-dir` 钉住（它会作为 `JAVA_HOME` 传给 Gradle）；**不再把 `org.gradle.java.home` 写进 gradle.properties**，那个绝对路径在 CI runner 上不存在会让 Gradle 直接起不来，CI 由 `setup-java` 提供 JDK 21 |
| Gradle | **9.3.1** | Flutter 3.50 强制要求 ≥ 9.3.1（低于会直接拒绝构建） |
| AGP | **9.1.1** | 同上，低于 9.1.1 会被 flutter-gradle-plugin 拒绝 |
| KGP | **2.2.20** | 2.1.0 对 Gradle 9 / AGP 9 太旧；且 `kotlinOptions.jvmTarget` 已废弃并编译报错，必须改顶层 `kotlin { compilerOptions { ... } }` |
| NDK | **27.0.12077973** | 本机 `28.2.13676358` 是**空壳目录**（无 `source.properties`），AGP 直接 `CXX1101`。已在 `build.gradle.kts` 钉住 27 |
| Windows 桌面 | VS 2026 + 「使用 C++ 的桌面开发」工作负载 + Windows 10/11 SDK + CMake | VS 2026 的 `CommonExtensions/Microsoft/CMake` 是空的，Flutter 依赖它；需另装 CMake 并进 PATH |
| 符号链接 | Windows 开发者模式 | 带插件的构建需要符号链接；开发者模式关闭时 `flutter pub get` 报 `Building with plugins requires symlink support` |

### 升级 Flutter 时连带要动的四处

Flutter 大版本升级会同时抬高 Gradle / AGP / KGP / NDK 的下限，缺一项都构建不过：

```text
android/gradle/wrapper/gradle-wrapper.properties   distributionUrl → gradle-9.3.1-all.zip
android/settings.gradle.kts                        com.android.application 9.1.1
                                                   org.jetbrains.kotlin.android 2.2.20
android/app/build.gradle.kts                       ndkVersion "27.0.12077973"
                                                   kotlin { compilerOptions { jvmTarget } }
```

两个配套事项：

1. **Gradle 发行包国内下载会被截断。** `services.gradle.org` 会 307 跳到 GitHub
   Releases，下到 15MB 左右断流，wrapper 报 `zip END header not found`。
   用腾讯镜像手动放到缓存目录即可（HTTP 200，234MB 完整）：
   ```bash
   D=$(ls -d ~/.gradle/wrapper/dists/gradle-9.3.1-all/*/ | head -1)
   curl -L -o "$D/gradle-9.3.1-all.zip" \
     https://mirrors.cloud.tencent.com/gradle/gradle-9.3.1-all.zip
   ```
2. **构建失败后要清 `build/` 再重试。** Kotlin 增量缓存会留下半截状态，
   表现为 `Could not close incremental caches in .../caches-jvm/...`，
   这个报错与代码无关，是上一次失败的残留。

`flutter doctor` 在本机会有多项 `crashed`，原因是它调用的 `reg.exe` 被安全策略禁用，
**不代表环境损坏**。判断能否构建以实际 `flutter build` 结果为准。

## 实测记录（2026-12-02）

对 `http://106.74.24.210:8081`（v1.0.0）与本机 dev 实例（`127.0.0.1:8787`）联调。

接口契约核对通过的部分：

| 能力 | 端点 | 结果 |
| --- | --- | --- |
| 实例信息 | `GET /api/v1/meta`、`/setup` | 通过，`needsSetup` 与 `officePreview` 均能读到 |
| 登录与会话 | `POST /api/v1/sessions` | 通过，Set-Cookie 双提交（`tdc_session` + `tdc_csrf`） |
| 身份与偏好 | `GET /api/v1/me`、`PATCH /preferences` | 通过 |
| 项目树 | `GET /api/v1/projects` | 通过，含内置收件箱 |
| 任务读写 | `GET/POST/PATCH/DELETE /tasks` | 通过 |
| 状态转换 | `POST /tasks/{id}/complete`、`reopen`、`start`、`cancel` | 通过 |
| 版本冲突 | `PATCH /tasks/{id}` 带旧 `version` | 如预期返回 409 |
| 我的一天 | `GET /api/v1/my-day` | 通过，三段来源可解析 |
| 日历 | `GET /api/v1/calendar` | 通过，`startDateLocal` 齐全 |
| 统计 | `GET /stats/summary`、`trend`、`completion` | 通过，空桶补 0 |
| 工时 | `POST /tasks/{id}/work-logs` | 通过，字段是 `date`（不是 `logDate`） |

`test/live_api_test.dart` 把这批核对做成了可重复运行的用例：

```bash
flutter test test/live_api_test.dart \
  --dart-define=LIVE=true \
  --dart-define=TDC_BASE=http://127.0.0.1:8787 \
  --dart-define=TDC_USER=admin \
  --dart-define=TDC_PASS=<密码>
```

不加 `LIVE=true` 时这些用例自动跳过，普通 `flutter test` 不需要实例。

## 实测中修掉的两个真问题

1. **CSRF 令牌拿不到，所有写操作失败。** Dart 的 `http` 包把多条 `Set-Cookie`
   合并成一条，且合并处逗号后**没有空格**，中间还夹着 `Expires=Fri, 01 Jan 2027`
   的日期逗号。按逗号或「逗号+空格」切都会切错。改为只认「逗号后紧跟 `name=`」
   的位置。该逻辑已抽成 `parseSetCookie` 并有单测钉住。
2. **`flutter doctor` 的 Windows / 设备检查全部 crashed。** 根因是它要调
   `reg.exe`，而本机安全策略禁用了该程序。不是环境问题，也不是可以在代码里绕的。

## 签名

`android/app/build.gradle.kts` 的 release 读 `android/key.properties`（不入库，
仓库里只有 `key.properties.example`）用项目发布密钥签名；证书是 RSA 4096、v2 签名。
文件缺失时会退回 debug 签名并打警告——产出的包不能用于发布，只够本地装包验证。

## 字体

显示字用 Source Serif 4（SIL OFL 1.1），已随 `assets/fonts` 分发，
授权原文在同目录 `SourceSerif4-LICENSE.md`。没有打包系统衬线字体（如 Georgia），
避免授权与跨平台一致性问题。

**中文必须显式给 fallback。** Source Serif 4 只有拉丁字形，而 Flutter 的
字体回退不会「因为主族是衬线就挑系统的衬线中文字体」，不写
`fontFamilyFallback` 的结果是标题里「中文黑体 + 英文衬线」混排，
看起来像字体没生效。`Type.displayFallback` 里按平台列了
NotoSerifCJK / Songti / SimSun。

## 工时与附件（2026-12-03）

两个模块都走通了真实实例与真机界面。

**工时**在任务详情里，两种录入：手工「记一笔」、前台「计时」。
计时停止后**不自动提交**，先弹确认框让用户核对日期与分钟再落库——
实测里最常见的修正是「少记了 20 分钟」，直接提交等于逼人删了重记。

一个必须记住的契约不对称：**请求体字段叫 `date`，响应字段叫 `logDate`**。
实测服务端就是如此，不是笔误。客户端按各自方向拼与读，联调用例专门断言
这一点，防止有人「顺手统一」成同名后静默拿到空日期。

时长输入用「时 + 分」两栏而不是单栏分钟：后端上限 1440，超过几乎必然
是把小时填进了分钟，而人记时间时想的是「一个半小时」，不是 90。

计时**起点落盘**：不是累计秒数，而是「开始时刻」。重进详情页、重启应用都能
接着走；超过 24 小时或起点在未来的计时会被自动丢弃（详见 `restorableTimerElapsed`）。

**附件**上传有两条入口：系统文件选择器（`file_picker`）与剪贴板文本，
30 MB 上限前置拦截。预览走应用内压栈页（图片用 `Image.memory`，
Office 转换后的 PDF 用 `pdfx` 逐页渲染）。

`sendMultipart` 里**不能手设 `Content-Type`**：multipart 的 boundary
必须由 `MultipartRequest` 自己生成，手写一个会丢 boundary 直接 400。
`_requireCsrf` 的参数类型也因此从 `http.Request` 放宽到 `BaseRequest`。

## 真机实测记录（Android 模拟器 API 36，2026-12-02）

走通了完整路径：连接实例 → 登录 → 我的一天 → 勾选完成 → 快速新建 →
任务详情 → 项目树 → 项目内任务 → 日历 → 统计。后端日志逐条核对过请求。

实测中发现并修掉的问题，都是**只有在真机上才看得见**的：

| 现象 | 根因 |
| --- | --- |
| 冷启动每次都要重新登录 | `boot()` 在 `_attach()` 已把状态设为 `ready` 之后又无条件覆盖成 `signedOut`。会话其实恢复成功了，只是状态被冲掉 |
| 所有写操作报「缺少 CSRF 令牌」 | `http` 包把多条 `Set-Cookie` 合并成一条且逗号后无空格，中间还夹着 `Expires=Fri, 01 Jan` 的日期逗号。改为正则只认「逗号后紧跟 `name=`」 |
| 启动白屏、无异常 | `MaterialApp` 给了 `locale` 却没给 `localizationsDelegates`。Material 组件取 `MaterialLocalizations` 拿到 null，崩在 `TextField` 的 decoration 上，错误信息完全看不出与本地化有关 |
| 图标消失 / 构建警告 | `uses-material-design: false`。`Icons.*` 来自 MaterialIcons 字体，关掉就不打包 |
| 登录按钮填完密码还是灰的 | 按钮可用态在构建时读取，字段变化没有触发重建。给 `LineField` 加 `onChanged` 回调 |
| 勾选框点不动 | 子级只声明 `onTapDown/onTapUp`，父级（整行开详情）的 `onTap` 会在竞技场里先被识别。子级要声明完整的 `onTap` |
| 列表/筛选/优先级胶囊被拉成整行宽 | `AnimatedContainer` 只要设了 `alignment`，就会扩展到约束允许的最大宽度。要么不设 `alignment`，要么用 `Center(widthFactor: 1)` 包住内容 |
| 底部导航压住最后一条内容 | `bottomNavigationBar` 不参与 body 布局，页面自己的滚动区必须显式留出 `kBottomInset(context)` |
| 窄屏日历标题被截成两个字 | 7 列在手机上每列约 48dp，放不下标题。窄屏默认周视图，且周视图改用「按天纵向列表」而不是 7 列网格 |
| 趋势图只剩一根针 | 30 天窗口里通常只有 1 天有数据，日桶折线退化成直线。按周聚合，桶少时补数据点 |
| 底部「新建」按钮无读屏名称 | 只有图标、没有文字。补 `Semantics(button: true, label: '新建任务')` |

### 用 uiautomator 定位而不是猜坐标

Flutter 的 canvas 渲染让截图看起来直观，但**屏幕坐标不能从截图直接读**——
状态栏、手势区、系统栏都会偏。真机驱动脚本应该：

```bash
adb shell uiautomator dump /sdcard/ui.xml
adb shell "cat /sdcard/ui.xml"
```

从语义树里读 `bounds="[x1,y1][x2,y2]"`，取中心点再 `input tap`。
本机模拟器的左侧 `systemGestures` 区占 x 0–78，落在这个区间里的点击会被系统吞掉，
勾选框的视觉中心刚好在里面——这是最容易被误判成「代码没生效」的一种情况。

## Windows 桌面

### 产物是 exe，但不能只拷 exe

```
build/windows/x64/runner/Release/
  todolistclient.exe                    91 KB   ← 启动器
  flutter_windows.dll                   21 MB   ← Flutter 引擎
  flutter_secure_storage_windows_plugin.dll
  data/                                        ← Dart 代码与资源
    app.so                                     ← 你的全部业务代码在这里
    flutter_assets/
    icudtl.dat
```

`todolistclient.exe` 只是 C++ 启动器，**业务代码在 `data/app.so`**。
所以：

- 改 Dart 代码后只需替换 `data/`，exe 不用重编（`flutter build windows` 会自己判断）；
- 分发必须整个 `Release` 目录一起打包，单独给 exe 一定跑不起来；
- 整个目录约 30 MB，压缩后约 12 MB。

### 本机构建要求

| 项 | 说明 |
| --- | --- |
| Visual Studio | 需装「使用 C++ 的桌面开发」工作负载。VS 2022（v17）与 VS 2026（v18）都行——Flutter 3.50 已识别 v18 |
| CMake | Flutter 优先用 VS 自带的 CMake（`CommonExtensions/Microsoft/CMake`）。若该组件没装，需单独安装 CMake 并让它进 PATH |
| 开发者模式 | **必须开启**。带插件的构建要创建 `flutter/ephemeral/.plugin_symlinks/` 软链接 |

### C++ 源文件必须存成 UTF-8 with BOM

`windows/runner/main.cpp` 含中文注释。中文 Windows 上 MSVC 默认按 936 代码页
读源文件，UTF-8 无 BOM 会被判为非法字符并触发 `C4819`，而本项目的 Windows
构建把警告当错误（`C2220`），于是编译直接失败：

```
main.cpp(1,1): error C2220: 以下警告被视为错误
main.cpp(1,1): warning C4819: 该文件包含不能在当前代码页(936)中表示的字符
```

两个解法：加 BOM，或在项目里设 `/utf-8`。这里选了加 BOM——只影响一个文件，
不动全局编译选项。窗口标题另外写成 `L"\u5F85\u529E"` 转义，避免标题本身
依赖源文件编码。

### 在无桌面的机器上验证：`--selftest`

客户端是 GUI 程序，但验收「能不能连上、能不能登录、数据对不对」不该只能靠人点。
自检模式在无界面下把同样的动作跑一遍，输出 JSON：

```bash
todolistclient.exe --selftest \
  --base=http://192.168.1.10:8081 \
  --user=admin --pass=*** \
  --report=C:\path\to\report.json
```

它覆盖 10 步：meta / setup / login / projects / my-day / tasks / calendar /
stats / write-roundtrip / logout，每步记录耗时与失败原因。任何一步失败
不中断，一次运行就能看到全貌。退出码 0 表示全通过。

**它是诊断工具，不替代界面验收**——界面好不好看、动效顺不顺，仍然要人看。

### 远端验证：`tool/win-remote.sh`

把「构建 → 推到测试机 → 启动 → 抓窗口图 → 取回」固化成一条命令：

```bash
bash tool/win-remote.sh
```

它解决的是三个必须按顺序做、顺序错了会得到假故障的步骤：

1. **必须先杀远端进程**，否则 `tar` 解压时 `app.so` 被占用，解压静默失败；
2. **只传 `data/`** 就够，除非改过 C++ 否则不用重传 exe；
3. **启动与截图都通过计划任务（InteractiveToken）执行**。通过 SSH 直接
   `start` 的进程落在 services 会话（会话 0），窗口不可见；而
   `CopyFromScreen` 抓到的是**调用方所在桌面**，于是截出一张纯黑的图——
   看起来像程序没起来，其实只是抓错了会话。

截图用 `PrintWindow(hwnd, hdc, PW_RENDERFULLCONTENT)` 而不是屏幕复制：
它由窗口句柄直接要一份绘制结果，不依赖调用方坐在哪个桌面，窗口被遮挡也能拿到。

计划任务的 XML 要用 **UTF-16** 编码、路径写**单个反斜杠**。用
`schtasks /tr` 传路径时它会把 `\` 规范化成 `/` 并多加尾斜杠
（实测变成 `C:/Users/dream/tdc-test/todolistclient.exe/`），
程序能启动但找不到 `data/`，窗口建不出来。



## 自动构建与发布（GitHub Actions）

`.github/workflows/build-release.yml` 一条流水线负责 Android APK 与 Windows 安装包
（**不含 iOS**；iOS 没有构建环境，暂不提供产物）。

| 触发 | 发布 | 版本 |
| --- | --- | --- |
| push `dev` | 固定预发布 `dev-build`：每次覆盖同一条 Release（prerelease） | `0.1.0-dev.<run_number>` |
| push `vX.Y.Z` tag（提交在 `main`） | 正式 Release | 原样 tag |
| push `vX.Y.Z-pre` tag 或 tag 打在 `dev` 的提交上 | prerelease | 原样 tag |
| 手动 `workflow_dispatch` | 同当前分支/tag 的规则 | 同上 |

一条 Release 挂四个文件：`-android.apk`、`-windows.msix`、`-windows.zip`（免安装版）、
`SHA256SUMS.txt`。版本号的判定、tag 归属哪条分支，都在 `scripts/ci-meta.sh` 里，
可以本地复跑：

```bash
GITHUB_REF_TYPE=branch GITHUB_REF=refs/heads/dev GITHUB_REF_NAME=dev \
GITHUB_SHA=$(git rev-parse HEAD) GITHUB_RUN_NUMBER=7 GITHUB_OUTPUT=/tmp/out \
  bash scripts/ci-meta.sh && cat /tmp/out
```

**运行记录清理**：`scripts/prune-actions-runs.py` 挂在同一条流水线末尾，每个 workflow
的每个分支只保留最近 5 条（tag 触发的统一归 `tags` 一组，否则 release 记录删不掉）。
不用定时任务：GitHub 的 schedule 在新建/长期无提交的仓库会被静默暂停。

**签名**：

- Android 用 `secrets.ANDROID_KEYSTORE_BASE64` / `ANDROID_KEYSTORE_PASSWORD` /
  `ANDROID_KEY_ALIAS` / `ANDROID_KEY_PASSWORD` 在 CI 里还原 `key.properties` 与
  `tdc-release.jks`；缺 secret 时退回 debug 签名，Release 说明里会标「不可用于发布」。
- Windows MSIX 用 `msix` 包自带的测试证书（自签），首次安装需在目标机信任证书。

**CI 环境与本地不同之处**：`org.gradle.java.home` 已从 `gradle.properties` 移除
（绝对是开发机路径，CI 上没有），本机靠 `flutter config --jdk-dir` 传递，
CI 靠 `actions/setup-java` 的 JDK 21；Android SDK 由 `android-actions/setup-android`
装 `platforms;android-37.0`、`build-tools;36.0.0`、`ndk;27.0.12077973`。
`org.gradle.jvmargs` 从 `-Xmx8G` 降到 `-Xmx4G`，私有仓库 runner 只有约 8GB 内存。
