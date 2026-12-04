import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../../app/app_state.dart';
import '../../app/toast.dart';
import '../../app/home_shell.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';
import '../features/connect/connect_page.dart';
import '../features/connect/login_page.dart';

/// 根组件。
///
/// 只做三件事：按 [AppState.stage] 选界面、按主题模式提供主题、
/// 把轻提示挂在最上层。业务逻辑一律不写在这里。
class AppRoot extends StatefulWidget {
  const AppRoot({super.key});

  @override
  State<AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<AppRoot> {
  final _state = AppState();
  final _toast = ToastCenter();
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
      SessionStage.ready => HomeShell(state: _state, toast: _toast),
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
