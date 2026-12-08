import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:pdfx/pdfx.dart';

import '../../app/app_state.dart';
import '../../app/toast.dart';
import '../../app/home_shell.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';
import '../../data/models.dart';
import '../features/connect/connect_page.dart';
import '../features/connect/login_page.dart';
import '../features/tasks/attachment_preview.dart';

/// 根组件。
///
/// 只做三件事：按 [AppState.stage] 选界面、按主题模式提供主题、
/// 把轻提示挂在最上层。业务逻辑一律不写在这里。
class AppRoot extends StatefulWidget {
  const AppRoot({
    super.key,
    this.demoBase,
    this.demoUser,
    this.demoPass,
    this.demoReport,
    this.autoLoginOnly = false,
    this.autoLoginTab = 0,
  });

  /// 演示/调试参数，全部为 null 表示正常运行。
  ///
  /// 只在传了对应启动参数时非空（见 main.dart）。
  /// 不设默认值：凭据和测试机地址不该有「默认」这种东西。
  final String? demoBase;
  final String? demoUser;
  final String? demoPass;
  final String? demoReport;

  /// 只做「连上 + 登录」，然后停在主界面，不跑附件预览那段。
  ///
  /// 为什么单独要这个开关：截图验证需要应用处在已登录的主界面上，
  /// 而自动化点击登录框在这台测试机上一直不稳（窗口句柄 API 在
  /// session 1 的计划任务里拿不到客户区尺寸，坐标算不出来）。
  /// 与其继续跟点击坐标较劲，不如让应用自己登录——验证工具多一个
  /// 开关，比让验证脚本模拟人手可靠得多。
  ///
  /// 用 `--auto-login` 开启，同样需要 `--base/--user/--pass` 齐全。
  /// 与 `--preview-demo` 互斥：那个会继续去开附件预览。
  final bool autoLoginOnly;

  /// 自动登录后落在哪个标签（0 我的一天 / 1 项目 / 2 日历 / 3 统计 / 4 设置）。
  ///
  /// 只对 `--auto-login` 生效。截图验证要检查某一页的排版时，
  /// 直接开在那一页比模拟点击侧栏可靠——合成点击在测试机上投递不稳。
  final int autoLoginTab;

  bool get previewDemo => demoBase != null && !autoLoginOnly;

  @override
  State<AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<AppRoot> {
  final _state = AppState();
  final _toast = ToastCenter();
  /// 见 build 里的说明：拿到 MaterialApp 内部的 Navigator。
  final _navKey = GlobalKey<NavigatorState>();
  late final AppLifecycleListener _lifecycle;
  bool _booted = false;

  @override
  void initState() {
    super.initState();
    // 冷启动：读上次的地址与会话。不阻塞首帧——先画一帧空白比
    // 让用户盯着原生启动图等待更好。
    //
    // 加超时的原因：平台存储偶发不响应（Web 上 crypto.subtle 在某些
    // 环境会挂起，Android 上 Keystore 被系统回收后也可能卡住）。
    // 没有兜底时表现是「一直白屏、无异常」，最难排查。
    // 超时后按「没有已存会话」处理，用户最多多点一次登录。
    // 先开缓存库再 boot：boot 里恢复会话后会立刻用缓存分区读首页，
    // 库没就绪的话第一次冷启动（断网）会拿不到缓存。
    // 失败不影响启动，只是退化为纯在线。
    // 通知服务初始化与缓存库并行：两者互不依赖，串行只会拉长首帧时间。
    unawaited(_state.notifications.init());
    _lifecycle = AppLifecycleListener(onResume: () {
      if (_booted && _state.stage == SessionStage.ready) {
        unawaited(_state.syncReminders());
        // 回到前台时日历也可能被用户在系统日历里改过，重同步一次。
        unawaited(_state.syncCalendar());
      }
    });

    _state
        .initCache()
        .timeout(const Duration(seconds: 3), onTimeout: () {})
        .catchError((Object e) {
          debugPrint('缓存库打开失败: $e');
        })
        .then((_) => _state.boot())
        .timeout(const Duration(seconds: 6), onTimeout: () {
          debugPrint('启动读取超时，按首次使用处理');
        })
        .catchError((Object e) {
          debugPrint('启动失败: $e');
        })
        .whenComplete(() {
          if (mounted) setState(() => _booted = true);
        });
    _state.addListener(_onState);
    _toast.addListener(_onToast);
    if (widget.previewDemo) unawaited(_runPreviewDemo());
    if (widget.autoLoginOnly) unawaited(_runAutoLogin());
  }

  /// 连上指定实例并登录，然后停在主界面。
  ///
  /// 供截图验证使用：脚本只需要「应用已在主界面」这个状态，不必模拟点击。
  /// 凭据同样全部来自启动参数，代码里不写。
  Future<void> _runAutoLogin() async {
    final base = widget.demoBase;
    final user = widget.demoUser;
    final pass = widget.demoPass;
    if (base == null || user == null || pass == null) return;

    // 等 boot 把上次的会话恢复完，再强制切到指定实例——否则 boot 会把
    // 旧地址读回来，登录到别的实例上（preview-demo 踩过这个坑）。
    for (var i = 0; i < 40 && !_booted; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (!mounted) return;

    try {
      await _state.connect(base);
      if (!mounted) return;

      // **无条件登录**，不判 stage。
      //
      // preview-demo 里写的是「stage 不是 ready 才登录」，那是错的：
      // connect 会尝试恢复上次保存的会话，能恢复时 stage 直接就是 ready，
      // 于是跳过登录；可那个会话在服务端可能早就失效了，第一请求就 401。
      // 调试开关的语义是「保证登进去」，所以这里直接登。
      final ok = await _state.login(user, pass);
      if (!mounted) return;
      debugPrint('AUTO_LOGIN ${ok ? "ok" : "failed"} stage=${_state.stage.name}');
    } catch (e) {
      debugPrint('AUTO_LOGIN threw: $e');
    }
  }

  /// 预览演示：连上指定实例，取一条可预览的附件并弹窗。
  ///
  /// 这是**验证工具**，不是产品功能：Office 预览要过 pdfx → pdfium，
  /// 而那条路在命令行自检里走不通（自检刻意不建 Flutter 引擎，
  /// openData 会抛 null check，但那是没引擎、不是 pdfium 坏了）。
  /// 只有真窗口能验，所以留一个开关让它可以脚本化重跑。
  ///
  /// 地址、账号、报告路径全部来自启动参数，不写死在代码里：
  /// 演示模式虽只用于测试机，但凭据一旦写进代码，哪天被打进正式包
  /// 就是实打实的隐患。
  Future<void> _runPreviewDemo() async {
    final base = widget.demoBase!;
    final user = widget.demoUser!;
    final pass = widget.demoPass!;
    final reportPath = widget.demoReport!;
    // 分阶段落盘，而不是只靠 debugPrint。
    //
    // release 包里 debugPrint 的输出不进控制台（也没有控制台可进），
    // 一旦某步卡住，只能看到「进程在跑但没结果」，分不清卡在连接、
    // 登录、拉列表还是渲染。写进文件，停在哪一步一目了然。
    Future<void> stage(String s) async {
      try {
        await File('$reportPath.stage').writeAsString(s);
      } catch (_) {}
    }

    final report = <String, Object?>{};
    try {
      await stage('wait-boot');
      // 等 boot 恢复完保存的会话，再强制切到指定实例。
      //
      // 不能只判「地址为空才连接」：boot 会把上次用的地址读回来，
      // 于是条件永远不成立，演示实际连的是**上一次保存的实例**
      // ——在测试机上那就是公网实例、真实用户数据。这一条踩过：
      // 一直预览出别人的图片，自己造的样本根本没碰到。
      for (var i = 0; i < 40 && !_booted; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      await stage('connect $base');
      await _state.connect(base);
      await stage('login stage=${_state.stage.name}');
      if (_state.stage != SessionStage.ready) {
        await _state.login(user, pass);
      }
      await stage('ready base=${_state.baseUrl?.value}');

      final page = await _state.api.tasks();
      await stage('tasks=${page.items.length}');

      // 优先挑 Office 附件：它走 pdfium，是最容易缺库失败的一段；
      // 图片走 Flutter 自带解码，出错概率低得多。要验就先验难的。
      Attachment? pick;
      for (final t in page.items) {
        final list = await _state.api.attachments(t.id);
        for (final a in list) {
          if (a.canPreview && previewKindOf(a.name) == PreviewKind.pdf) {
            pick = a;
            break;
          }
        }
        if (pick != null) break;
      }
      if (pick == null) {
        for (final t in page.items) {
          final list = await _state.api.attachments(t.id);
          for (final a in list) {
            if (a.canPreview &&
                previewKindOf(a.name) != PreviewKind.unsupported) {
              pick = a;
              break;
            }
          }
          if (pick != null) break;
        }
      }
      if (pick == null) {
        report['error'] = '没有可预览的附件';
        await File(reportPath).writeAsString(jsonEncode(report));
        return;
      }

      await stage('fetch ${pick.name}');
      final bytes = await _state.api.downloadPreview(pick.id);
      if (!mounted) return;
      final kind = previewKindOf(pick.name);
      report['name'] = pick.name;
      report['kind'] = kind.name;
      report['bytes'] = bytes.length;

      // 先单独跑一遍渲染再弹窗：报告落盘后，即使弹窗交互卡住也不影响结论。
      await stage('render');
      if (kind == PreviewKind.pdf) {
        try {
          final doc = await PdfDocument.openData(Uint8List.fromList(bytes));
          report['pages'] = doc.pagesCount;
          report['render'] = 'ok';
          await doc.close();
        } catch (e) {
          report['render'] = 'failed';
          report['error'] = '$e';
        }
      } else {
        try {
          final codec = await ui.instantiateImageCodec(Uint8List.fromList(bytes));
          final frame = await codec.getNextFrame();
          report['render'] = 'ok';
          report['width'] = frame.image.width;
          report['height'] = frame.image.height;
          frame.image.dispose();
        } catch (e) {
          report['render'] = 'failed';
          report['error'] = '$e';
        }
      }
      await File(reportPath).writeAsString(jsonEncode(report));
      await stage('done ${report['render']}');

      // 等首帧再弹窗。
      //
      // initState 里直接 push 会拿到还没挂到树上的 Navigator：
      // 找不到就抛「Null check operator used on a null value」，而这个错
      // 和渲染无关——报告已经写完了，看着像渲染失败，实际只是路由时机
      // 太早。等一帧，让 Navigator 就位。
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final nav = _navKey.currentState;
      if (nav == null) {
        await stage('no-navigator');
        return;
      }
      final chosen = pick;
      await nav.push(
        PageRouteBuilder<void>(
          pageBuilder: (_, __, ___) => AttachmentPreviewPage(
            title: chosen.name,
            bytes: Uint8List.fromList(bytes),
            kind: kind,
          ),
        ),
      );
    } catch (e, st) {
      // 把堆栈也带上。只写 `$e` 时，「Null check operator used on a null
      // value」这种消息完全不指位置，等于没报错——之前就在这一步反复
      // 空转了好几轮，因为看不出是哪一行。
      report['error'] = '$e';
      report['stack'] = st.toString().split('\n').take(12).join(' | ');
      try {
        await stage('failed $e @ $st');
        await File(reportPath).writeAsString(jsonEncode(report));
      } catch (_) {}
    }
  }

  void _onState() {
    if (mounted) setState(() {});
  }

  void _onToast() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _state.removeListener(_onState);
    _toast.removeListener(_onToast);
    _state.dispose();
    _toast.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '待办',
      // navigatorKey 有两个用处，缺一不可：
      //
      // 1. 让在 MaterialApp 之外拿到的 context 也能弹窗。AppRoot 的
      //    context 在 MaterialApp **之上**，而 Navigator 在 MaterialApp
      //    内部——`Navigator.of(该 context)` 返回 null，showDialog 直接抛
      //    「Null check operator used on a null value」。这不是本地化问题，
      //    是找不到 Navigator。
      // 2. 启动期（initState 之后、首帧之前）就能定位到 Navigator，
      //    演示与引导类逻辑不用赌首帧时机。
      navigatorKey: _navKey,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.build(Brightness.light),
      darkTheme: AppTheme.build(Brightness.dark),
      themeMode: _state.themeMode,
      // 固定中文界面，但**必须同时给 localizationsDelegates**。
      // 只写 locale 而不注册代理，Material 组件取 MaterialLocalizations
      // 会拿到 null 并直接崩在 TextField 的 decoration 上——
      // 报错信息是「Null check operator used on a null value」，
      // 完全看不出跟本地化有关，这个坑值得记一笔。
      locale: const Locale('zh', 'CN'),
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
      builder: (context, child) => MediaQuery.withClampedTextScaling(
        // 限制系统字号放大到 1.4 倍。再大的话本应用里的大标题会把
        // 版面撑破，而用户真正需要放大的是正文——这部分随系统走。
        maxScaleFactor: 1.4,
        child: child ?? const SizedBox.shrink(),
      ),
      home: Stack(
        children: [
          Positioned.fill(child: _screen()),
          // 提示浮在最上层，不参与布局。
          Positioned(
            left: 0,
            right: 0,
            bottom: Space.x6,
            child: _ToastLayer(toast: _toast),
          ),
        ],
      ),
    );
  }

  Widget _screen() {
    if (!_booted) {
      return const _Splash();
    }
    return switch (_state.stage) {
      SessionStage.connecting => ConnectPage(state: _state),
      SessionStage.signedOut => LoginPage(state: _state),
      SessionStage.ready => HomeShell(
          state: _state,
          toast: _toast,
          initialTab: widget.autoLoginOnly ? widget.autoLoginTab : 0,
        ),
    };
  }
}

/// 启动间隙。不画 Logo 动画——这一帧通常不到 300ms，
/// 动起来反而像卡了一下。
class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return ColoredBox(color: c.paper, child: const SizedBox.expand());
  }
}

/// 提示层。
///
/// 用 AnimatedSwitcher 而不是自己管动画：同一时刻只有一条提示，
/// 切换时前一条淡出、后一条淡入并微微上移，读起来像一句话被替换。
class _ToastLayer extends StatelessWidget {
  const _ToastLayer({required this.toast});

  final ToastCenter toast;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final msg = toast.current;

    return IgnorePointer(
      ignoring: msg == null,
      child: Center(
        child: AnimatedSwitcher(
          duration: Motion.move,
          switchInCurve: Motion.out,
          switchOutCurve: Motion.into,
          transitionBuilder: (child, anim) => FadeTransition(
            opacity: anim,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.25),
                end: Offset.zero,
              ).animate(anim),
              child: child,
            ),
          ),
          child: msg == null
              ? const SizedBox.shrink()
              : Container(
                  key: ValueKey(msg.id),
                  constraints: const BoxConstraints(maxWidth: 460),
                  margin: const EdgeInsets.symmetric(horizontal: Space.x5),
                  padding: const EdgeInsets.symmetric(
                    horizontal: Space.x4,
                    vertical: Space.x3,
                  ),
                  decoration: BoxDecoration(
                    color: msg.tone == ToastTone.danger ? c.danger : c.ink,
                    borderRadius: BorderRadius.circular(Radii.full),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (msg.tone == ToastTone.danger) ...[
                        Icon(Icons.error_outline_rounded, size: 14, color: c.paper),
                        const SizedBox(width: Space.x2),
                      ],
                      Flexible(
                        child: Text(
                          msg.text,
                          style: Type.tiny(c).copyWith(color: c.paper, fontSize: 12.5),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}
