import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/version_label.dart';
import '../../design/app_theme.dart';
import '../../design/brand.dart';
import '../../design/tokens.dart';

/// 连接实例。
///
/// 这是冷启动的第一屏，承担一个很具体的问题：「我的实例在哪」。
/// 不做功能介绍、不做品牌叙述——用户已经知道自己在装什么，
/// 挡住他的是地址这一格。
class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key, required this.state});

  final AppState state;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    // 上次用过的地址预填进来，绝大多数情况下用户只需点一下「连接」。
    _controller.text = widget.state.baseUrl?.value ?? '';
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final input = _controller.text.trim();
    if (input.isEmpty || _submitting) return;
    setState(() => _submitting = true);
    await widget.state.connect(input);
    if (mounted) setState(() => _submitting = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTheme.of(context);
    final c = t.colors;
    final wide = MediaQuery.sizeOf(context).width >= 780;
    final error = widget.state.lastError;

    final intro = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // 品牌标识放在标题上方：这是用户看到的第一屏，
        // 先认得出「这是待办」比先看到「连接」更自然。
        const BrandMark(size: 28),
        const SizedBox(height: Space.x4),
        Text('连接', style: Type.label(c)),
        const SizedBox(height: Space.x3),
        Text(
          '你的实例',
          style: (wide ? Type.displayLarge(c) : Type.displayMedium(c)),
        ),
        const SizedBox(height: Space.x4),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Text(
            '输入服务地址，含协议与端口。',
            style: Type.bodyDim(c),
          ),
        ),
      ],
    );

    final form = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('服务地址', style: Type.label(c)),
        const SizedBox(height: Space.x2),
        TextField(
          controller: _controller,
          focusNode: _focus,
          autofocus: !wide,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.go,
          onSubmitted: (_) => _submit(),
          enabled: !_submitting,
          style: Type.body(c).copyWith(fontFeatures: const []),
          decoration: InputDecoration(
            hintText: 'http://192.168.1.10:8081',
            hintStyle: Type.body(c).copyWith(color: c.ink4),
            border: UnderlineInputBorder(
              borderSide: BorderSide(color: c.line),
            ),
            enabledBorder: UnderlineInputBorder(
              borderSide: BorderSide(color: c.line),
            ),
            focusedBorder: UnderlineInputBorder(
              borderSide: BorderSide(color: c.ink),
            ),
            contentPadding: const EdgeInsets.symmetric(vertical: Space.x2),
            isDense: true,
          ),
        ),
        if (error != null) ...[
          const SizedBox(height: Space.x3),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.error_outline_rounded, size: 14, color: c.danger),
              const SizedBox(width: Space.x2),
              Expanded(
                child: Text(error, style: Type.tiny(c).copyWith(color: c.danger)),
              ),
            ],
          ),
        ],
        const SizedBox(height: Space.x5),
        PrimaryButton(
          label: _submitting ? '连接中' : '连接',
          busy: _submitting,
          onTap: _submit,
        ),
        const SizedBox(height: Space.x4),
        Text(
          'HTTP 下密码为明文传输，建议只在可信网络使用。',
          style: Type.tiny(c).copyWith(color: c.ink4, height: 1.6),
        ),
        const SizedBox(height: Space.x4),
        Align(
          alignment: Alignment.centerLeft,
          child: ClientVersionLabel(version: widget.state.clientVersion),
        ),
      ],
    );

    return Scaffold(
      backgroundColor: c.paper,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(
              horizontal: wide ? Space.x9 : Space.x5,
              vertical: Space.x8,
            ),
            child: ConstrainedBox(
              // 两栏的上限收到 760：这一屏只有一标题 + 一表单，
              // 再宽会让中间的空白比内容还显眼。右栏改成 2:3 的弹性宽度，
              // 不再固定 380，窄窗口下不会被挤扁。
              constraints: const BoxConstraints(maxWidth: 760),
              child: wide
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(flex: 5, child: intro),
                        const SizedBox(width: Space.x7),
                        Expanded(flex: 4, child: form),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        intro,
                        const SizedBox(height: Space.x8),
                        form,
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 主按钮。
///
/// 按下即时、抬起从容：按压时长 [Motion.press]，回弹 [Motion.move]。
/// 这是全应用唯一使用实心填充的控件，用来标出「这里只有一个主操作」。
class PrimaryButton extends StatefulWidget {
  const PrimaryButton({
    super.key,
    required this.label,
    required this.onTap,
    this.busy = false,
    this.enabled = true,
    this.expand = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool busy;
  final bool enabled;
  final bool expand;

  @override
  State<PrimaryButton> createState() => _PrimaryButtonState();
}

class _PrimaryButtonState extends State<PrimaryButton> {
  bool _pressed = false;
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final active = widget.enabled && !widget.busy;

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: active ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: active ? (_) => setState(() => _pressed = true) : null,
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: active
            ? (_) {
                setState(() => _pressed = false);
                widget.onTap();
              }
            : null,
        child: AnimatedScale(
          scale: _pressed ? 0.985 : 1,
          duration: _pressed ? Motion.press : Motion.move,
          curve: _pressed ? Motion.settle : Motion.spring,
          child: AnimatedContainer(
            duration: Motion.hover,
            curve: Motion.settle,
            height: 44,
            width: widget.expand ? double.infinity : null,
            padding: const EdgeInsets.symmetric(horizontal: Space.x5),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              // hover 时换到强调色：一个明确的「这里可以点」信号，
              // 而不是把底色加深一点让人看不出来。
              color: !active
                  ? c.ink.withValues(alpha: 0.35)
                  : _hover
                      ? c.accent
                      : c.ink,
              borderRadius: BorderRadius.circular(Radii.sm),
            ),
            child: widget.busy
                ? SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.6,
                      valueColor: AlwaysStoppedAnimation(c.paper),
                    ),
                  )
                : Text(
                    widget.label,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1,
                      fontWeight: FontWeight.w500,
                      letterSpacing: 0.1,
                      color: c.paper,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// 次按钮：细边框，用于「取消」「换一个地址」这类不改变主流程的动作。
class GhostButton extends StatefulWidget {
  const GhostButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.danger = false,
    this.enabled = true,
  });

  final String label;
  final VoidCallback onTap;
  final IconData? icon;
  final bool danger;
  final bool enabled;

  @override
  State<GhostButton> createState() => _GhostButtonState();
}

class _GhostButtonState extends State<GhostButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final base = widget.danger ? c.danger : c.ink2;
    final borderColor = widget.danger
        ? c.danger.withValues(alpha: _hover ? 1 : 0.35)
        : _hover
            ? c.lineStrong
            : c.line;

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: widget.enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.enabled ? widget.onTap : null,
        child: AnimatedOpacity(
          opacity: widget.enabled ? 1 : 0.45,
          duration: Motion.hover,
          child: AnimatedContainer(
            duration: Motion.hover,
            curve: Motion.settle,
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: Space.x4),
            decoration: BoxDecoration(
              border: Border.all(color: borderColor),
              borderRadius: BorderRadius.circular(Radii.sm),
              color: _hover
                  ? (widget.danger ? c.dangerSoft : c.paperSunk)
                  : Colors.transparent,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.icon != null) ...[
                  Icon(widget.icon, size: 15, color: base),
                  const SizedBox(width: Space.x2),
                ],
                Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1,
                    fontWeight: FontWeight.w500,
                    color: base,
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

/// 细线输入框。全局统一的文本输入样式：只有底线，没有四周方框。
///
/// 用底线而不是完整边框，是因为表单里常常连着好几个字段，
/// 一堆方框会让版面变成表格；底线只标记「这里能输入」。
class LineField extends StatelessWidget {
  const LineField({
    super.key,
    required this.controller,
    this.label,
    this.hint,
    this.obscure = false,
    this.keyboardType,
    this.textInputAction,
    this.onSubmitted,
    this.enabled = true,
    this.autofocus = false,
    this.focusNode,
    this.trailing,
    this.onChanged,
  });

  final TextEditingController controller;
  final String? label;
  final String? hint;
  final bool obscure;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;
  final bool enabled;
  final bool autofocus;
  final FocusNode? focusNode;
  final Widget? trailing;

  /// 每次输入变化都会调用。父组件据此重建以刷新按钮可用态。
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label != null) ...[
          Text(label!, style: Type.label(c)),
          const SizedBox(height: Space.x1),
        ],
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                focusNode: focusNode,
                obscureText: obscure,
                keyboardType: keyboardType,
                textInputAction: textInputAction,
                onSubmitted: onSubmitted,
                onChanged: onChanged,
                enabled: enabled,
                autofocus: autofocus,
                style: Type.body(c),
                decoration: InputDecoration(
                  hintText: hint,
                  hintStyle: Type.body(c).copyWith(color: c.ink4),
                  border: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
                  enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
                  focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.ink)),
                  disabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.lineSoft)),
                  contentPadding: const EdgeInsets.symmetric(vertical: Space.x2),
                  isDense: true,
                ),
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: Space.x2),
              trailing!,
            ],
          ],
        ),
      ],
    );
  }
}
