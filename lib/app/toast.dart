import 'dart:async';

import 'package:flutter/material.dart';

import '../design/app_theme.dart';
import '../design/tokens.dart';

/// 轻量操作反馈。
///
/// 同一时刻只保留最近一条：这个应用的操作几乎都是「立刻看到结果」的，
/// 堆三条提示会把视线从任务上拽走。错误停留更久，因为用户需要读完。
///
/// 三种语气：
///   - [ToastTone.success] 操作完成（保存、上传、完成、恢复……），绿色对勾；
///   - [ToastTone.neutral] 中性说明（「今天不再显示」这类状态变化）；
///   - [ToastTone.danger]  失败或需要用户处理的问题，停留更久。
class ToastCenter extends ChangeNotifier {
  ToastCenter();

  ToastMessage? _current;
  ToastMessage? get current => _current;

  Timer? _timer;
  int _seq = 0;

  /// 中性提示。用于不算「成功」的状态变化。
  void show(String message) =>
      _push(message, ToastTone.neutral, const Duration(milliseconds: 2200));

  /// 操作成功提示。这类提示要让人一眼看到，所以用绿色对勾并稍长停留。
  void success(String message) =>
      _push(message, ToastTone.success, const Duration(milliseconds: 2400));

  /// 错误提示。停留更久，因为用户需要读完。
  void error(String message) =>
      _push(message, ToastTone.danger, const Duration(milliseconds: 5200));

  void dismiss() {
    _timer?.cancel();
    _current = null;
    notifyListeners();
  }

  void _push(String message, ToastTone tone, Duration stay) {
    _timer?.cancel();
    _seq++;
    _current = ToastMessage(id: _seq, text: message, tone: tone);
    notifyListeners();
    _timer = Timer(stay, () {
      if (_current?.id == _seq) {
        _current = null;
        notifyListeners();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

enum ToastTone { success, neutral, danger }

@immutable
class ToastMessage {
  const ToastMessage({required this.id, required this.text, required this.tone});

  final int id;
  final String text;
  final ToastTone tone;
}


/// 提示气泡层。
///
/// 固定在页面底部居中，浮在所有路由之上——必须挂在 MaterialApp.builder
/// 里而不是 home 的 Stack 里：任务详情、项目详情都是压栈整页，挂在
/// home 里的提示会被后压进来的路由整块盖住，「已保存」这类提示根本
/// 看不见（这是真实出现过的 bug）。
///
/// 视觉对齐 Web 的 `.alert-success`：浅色调底 + 同色系边框与图标，
/// 而不是一个深色小胶囊。成功用绿色对勾，失败用红色感叹，中性用信息图标。
class ToastOverlay extends StatelessWidget {
  const ToastOverlay({super.key, required this.toast});

  final ToastCenter toast;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: toast,
      builder: (context, _) {
        final c = AppTheme.of(context).colors;
        final mq = MediaQuery.of(context);
        final msg = toast.current;
        // 窄屏底部有 56px 高的导航栏（home_shell 的 kBottomBarHeight），
        // 提示要浮在它上面，否则正好压在导航上。
        final bottomBar = mq.size.width < 760 ? 56.0 : 0.0;
        final bottom = mq.padding.bottom + bottomBar + Space.x6;

        return Positioned(
          left: 0,
          right: 0,
          bottom: bottom,
          // 必须包一层透明 Material：提示层挂在 Navigator 之外，没有
          // Material 祖先时 Text 会继承 WidgetsApp 的错误默认样式
          // （黄色双下划线），气泡文字底下会出现一条黄线。
          child: Material(
            type: MaterialType.transparency,
            child: IgnorePointer(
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
                      begin: const Offset(0, 0.18),
                      end: Offset.zero,
                    ).animate(anim),
                    child: child,
                  ),
                ),
                child: msg == null
                    ? const SizedBox.shrink()
                    : _ToastCard(
                        key: ValueKey(msg.id),
                        message: msg,
                        colors: c,
                        onDismiss: toast.dismiss,
                      ),
              ),
            ),
          ),
          ),
        );
      },
    );
  }
}

class _ToastCard extends StatelessWidget {
  const _ToastCard({
    super.key,
    required this.message,
    required this.colors,
    required this.onDismiss,
  });

  final ToastMessage message;
  final AppColors colors;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final (bg, fg, icon) = switch (message.tone) {
      ToastTone.success => (c.okSoft, c.ok, Icons.check_circle_rounded),
      ToastTone.danger => (c.dangerSoft, c.danger, Icons.error_outline_rounded),
      ToastTone.neutral => (c.surface, c.ink2, Icons.info_outline_rounded),
    };

    return Container(
      constraints: const BoxConstraints(maxWidth: 460),
      margin: const EdgeInsets.symmetric(horizontal: Space.x5),
      padding: const EdgeInsets.fromLTRB(Space.x4, Space.x3, Space.x2, Space.x3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(Radii.md),
        border: Border.all(
          color: message.tone == ToastTone.neutral
              ? c.line
              : fg.withValues(alpha: 0.35),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: c.isDark ? 0.45 : 0.12),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 18, color: fg),
          ),
          const SizedBox(width: Space.x2),
          Flexible(
            child: Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Text(
                message.text,
                style: Type.small(c).copyWith(
                  color: fg,
                  fontWeight: FontWeight.w500,
                  height: 1.35,
                  decoration: TextDecoration.none,
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          const SizedBox(width: Space.x2),
          _ToastCloseButton(color: c.ink4, onTap: onDismiss),
        ],
      ),
    );
  }
}

class _ToastCloseButton extends StatefulWidget {
  const _ToastCloseButton({required this.color, required this.onTap});

  final Color color;
  final VoidCallback onTap;

  @override
  State<_ToastCloseButton> createState() => _ToastCloseButtonState();
}

class _ToastCloseButtonState extends State<_ToastCloseButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.all(Space.x1),
          child: Icon(
            Icons.close_rounded,
            size: 16,
            color: _hover ? widget.color : widget.color.withValues(alpha: 0.6),
          ),
        ),
      ),
    );
  }
}
