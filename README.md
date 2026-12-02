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
flutter build apk --release        # 发布包（当前用 debug 签名，见下文）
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
| Flutter | 3.35.3 / Dart 3.9.2 | SDK 在 `E:\Software\flutter`，未加进系统 PATH |
| Android SDK | 已装 platform-tools、build-tools、NDK | `cmdline-tools` 缺失，`flutter doctor` 会报缺组件；不影响构建 |
| JDK | **21** | Android Studio 自带的旧 jbr 缺 `lib/jvm.cfg`；2026 版 jbr 是 JDK 25，Gradle 8.12 不认。已在 `android/gradle.properties` 钉住 `org.gradle.java.home` |
| Windows 桌面 | VS 2026 + 「使用 C++ 的桌面开发」工作负载 + Windows 10/11 SDK | 本机 VS 装了但**未装 C++ 工作负载**，`flutter build windows` 会报 `Unable to find suitable Visual Studio toolchain` |
| 符号链接 | Windows 开发者模式 | 带插件的构建需要符号链接；开发者模式关闭时 `flutter pub get` 报 `Building with plugins requires symlink support` |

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

`android/app/build.gradle.kts` 的 release 目前沿用 debug 签名，只够本地装包验证。
正式分发前需要生成 keystore 并把配置挪到不进版本控制的位置。

## 字体

显示字用 Source Serif 4（SIL OFL 1.1），已随 `assets/fonts` 分发，
授权原文在同目录 `SourceSerif4-LICENSE.md`。没有打包系统衬线字体（如 Georgia），
避免授权与跨平台一致性问题。

**中文必须显式给 fallback。** Source Serif 4 只有拉丁字形，而 Flutter 的
字体回退不会「因为主族是衬线就挑系统的衬线中文字体」，不写
`fontFamilyFallback` 的结果是标题里「中文黑体 + 英文衬线」混排，
看起来像字体没生效。`Type.displayFallback` 里按平台列了
NotoSerifCJK / Songti / SimSun。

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

