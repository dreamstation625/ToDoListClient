<div align="center">
  <img src="assets/brand/todolistcloud-mark.png" width="100" height="100" alt="" />
  <h1>待办 · ToDoListClient</h1>
  <p><strong>自建 ToDoListCloud 的 Android 与 Windows 客户端。</strong></p>
  <p>手机上随手记，电脑上排期；打开就是「我的一天」，数据始终留在自己的实例里。</p>
</div>

<div align="center">

[![Android 7.0+ · Windows](https://img.shields.io/badge/Platform-Android%207.0%2B%20%C2%B7%20Windows-167568)](https://github.com/dreamstation625/ToDoListClient/releases)
[![Flutter](https://img.shields.io/badge/Flutter-3.50.1-167568?logo=flutter&logoColor=white)](https://flutter.dev)
[![GitHub Actions](https://img.shields.io/badge/Build-GitHub%20Actions-167568?logo=githubactions&logoColor=white)](https://github.com/dreamstation625/ToDoListClient/actions)
[![AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-167568)](LICENSE)

**[功能](#功能) · [下载与安装](#下载与安装) · [连接实例](#连接实例) · [本地开发](#本地开发) · [文档](#文档)**

</div>

![待办客户端：「我的一天」、日历周视图与任务详情。](docs/images/overview.png)

## 功能

| 你要做的事 | 可以怎么做 |
| --- | --- |
| **每天先做什么** | 在「我的一天」看今日计划、逾期任务与手动加入的事项，每条任务行显示「开始」「截止」时间（未设置的显示占位符「-」）。在「我的一天」快速新增会自动加入今天，跨天未完成的可以一键「全部搬过来」，也可以从项目或搜索结果把任务「加入今天」 |
| **怎么拆任务和排时间** | 浏览多级项目树，任务支持状态转换、优先级、前置依赖、一级子任务和重复规则（固定周期或完成后重复）。日历按周或月浏览，甘特图查看排期、前置依赖与冲突 |
| **一屏看完全部任务** | 「项目」标签页默认进入「全部任务」：跨项目、含已完成/已取消，按未完成与已结束分组并显示所属项目，每条任务行摊开显示「开始」「截止」时间（没设置的一端显示占位符「-」）；「全部」与状态胶囊可多选筛选，支持排序与「加载更多」；头部「项目」入口仍可进入项目树做新建、改名、删除与逐项目查看，项目内任务列表同样显示开始与截止 |
| **怎样跟住提醒** | 给任务设置开始前、截止前或指定时刻的多次提醒，可延后到明天 09:00 或取消延后，并查看发送记录。Android 与 Windows 支持本机定时通知，Android 还可把任务单向同步到系统日历 |
| **把资料和任务放在一起** | 「说明」支持与 Web 一致的 Markdown 编辑：所见即所得 / 源码 · 预览两种模式，标题、加粗、斜体、删除线、列表、任务列表、引用、代码块、表格、链接与文件上传；图片以 `attachment://` 引用并在预览里带鉴权加载。附件可从系统文件选择器上传，或把剪贴板文本存成 Markdown（选择文件时 32 MB 上限前置拦截）。图片与 Office 转换后的 PDF 在应用内预览，不需要跳出应用。工时支持手工登记与前台计时，计时起点落盘，重启应用可继续 |
| **操作有回应** | 保存、上传、完成、恢复等成功操作弹出绿色对勾气泡（对齐 Web 的提示样式），失败用红色气泡并停留更久；气泡浮在所有页面之上（压栈的任务详情、项目详情也能看到），可点 × 立即关闭，窄屏自动避开底部导航栏 |
| **列表总是最新的** | 在任何入口新建任务、在详情里保存、完成或删除后，我的一天、全部任务、项目详情、日历、统计、甘特会自动静默刷新；每个列表页头部都有手动刷新按钮（成功弹「已刷新」气泡，离线时提示显示的是缓存） |
| **复盘进度与保管数据** | 统计页查看完成数、进行中、逾期、按时完成率、实际与预计工时以及新增与完成趋势。已同步内容按「实例地址｜账号」缓存在本机，断网重启仍可浏览，恢复后点重试回到在线 |

Windows 与 Android 共用一个 Flutter 工程，通过 ToDoListCloud 的 REST API 读写数据；业务规则、时区和版本冲突都以服务端为准。支持浅色、深色与跟随系统主题，设置页可切换时区、修改密码、检查更新（可配 GitHub 加速源）、退出登录或切换实例。Windows 版还支持开机自启动（MSIX 安装版走系统 StartupTask，免安装版写当前用户的启动项，开关在设置页）与系统托盘：任务栏通知区域常驻应用图标，关闭窗口默认隐藏到托盘（左键单击恢复，右键「显示主窗口 / 退出」），「关闭窗口时」可在设置页切为「直接退出」。任务「说明」与 Web 共用同一份 Markdown 源码，客户端编辑不会把表格、任务列表等格式改写成别的形式。

## 下载与安装

从 [GitHub Releases](https://github.com/dreamstation625/ToDoListClient/releases) 下载。自动构建产物**不含 iOS**。

| 平台 | 文件 | 说明 |
| --- | --- | --- |
| Android | `todolistclient-<版本>-android.apk` | 发布密钥签名，最低 Android 7.0（API 24），直接安装 |
| Windows · 安装包 | `todolistclient-<版本>-windows.msix` | MSIX 安装包，自签证书，首次安装前需信任该证书 |
| Windows · 免安装版 | `todolistclient-<版本>-windows.zip` | 解压整个目录后运行 `todolistclient.exe`，不要只挑出 exe |
| 校验值 | `SHA256SUMS.txt` | 以上文件的 SHA-256 |

发布通道：

| 触发 | Release | 版本 |
| --- | --- | --- |
| push `dev` | 固定预发布 `dev-build`（每次覆盖同一条 prerelease） | `0.0.7-pre.<n>`（`n` 按当前基础版本从 1 重新计数） |
| push `vX.Y.Z`（提交在 `main`） | 正式 Release | 标签名 |
| push `vX.Y.Z-rc.1`（或标签打在 `dev` 的提交上） | 预发布 prerelease（版本号带 `-pre`，已有后缀则原样） | 标签名 + `-pre` |

版本号判定、运行记录每分支只保留 5 条、Android 签名 secrets 与 Windows 自签证书的说明见 [开发文档](docs/开发文档.md)。

## 连接实例

首次启动输入自建 ToDoListCloud 实例的地址，含协议与端口：

- 局域网：`http://192.168.1.10:8081`
- 公网 HTTPS：`https://todo.example.com`
- 反向代理子路径：`https://example.com/todo`

地址会归一化后保存：省略协议时按 `http://` 补全，去掉尾部斜杠，保留子路径；同一实例的不同写法不会产生两份会话。连接前先调 `GET /api/v1/meta` 与 `GET /api/v1/setup` 确认实例及是否已初始化，未初始化的实例在登录页完成首次建号。会话 Cookie 与 CSRF 令牌保存在系统安全存储中；HTTP 下密码为明文传输，连接页会在提交前给出提示。

## 本地开发

使用 Flutter 3.50.1 与 Dart 3.14.0。Android 构建需要 JDK 21 与 Android SDK（`platforms;android-37.0`、`build-tools;36.0.0`、`ndk;27.0.12077973`）；Windows 桌面构建需要 Visual Studio 的「使用 C++ 的桌面开发」工作负载、Windows SDK 与 CMake，并开启 Windows 开发者模式。完整的工具链版本、踩坑与签名配置见 [开发文档附录](docs/开发文档.md)。

```bash
git clone --branch dev https://github.com/dreamstation625/ToDoListClient.git
cd ToDoListClient
flutter pub get
flutter analyze
flutter test
```

运行：

```bash
flutter run -d windows             # Windows 桌面
flutter devices                    # 查看设备
flutter run -d <设备ID>            # Android 真机或模拟器
```

`test/live_api_test.dart` 需要可达的实例，通过 `--dart-define` 传入地址与账号；不加 `LIVE` 时这些用例自动跳过，普通 `flutter test` 不需要实例：

```bash
flutter test test/live_api_test.dart \
  --dart-define=LIVE=true \
  --dart-define=TDC_BASE=http://127.0.0.1:8787 \
  --dart-define=TDC_USER=admin \
  --dart-define=TDC_PASS=<密码>
```

提交改动以 `dev` 为目标分支，`main` 只用于正式发布；发布正式版时在 `main` 上打 `vX.Y.Z` 标签。

## 文档

| 文档 | 内容 |
| --- | --- |
| [开发文档](docs/开发文档.md) | 产品范围、页面与操作、API 契约映射、缓存与通知规则、进度台账、构建环境与实现要点 |
| [ToDoListCloud](https://github.com/dreamstation625/ToDoListCloud) | 服务端、部署说明与 OpenAPI 契约；客户端测试不需要服务端源码 |
| [GitHub Issues](https://github.com/dreamstation625/ToDoListClient/issues) | 报告问题或讨论功能 |

## 许可证

[GNU Affero General Public License v3.0](LICENSE)
