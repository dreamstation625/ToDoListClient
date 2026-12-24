import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/version_label.dart';
import '../../design/app_theme.dart';
import '../../design/brand.dart';
import '../../design/tokens.dart';
import '../connect/connect_page.dart';

/// 登录。
///
/// 实例地址已知，这一屏只问账号密码。首启未初始化时切成「创建账号」，
/// 但共用同一个表单骨架——两种情形的差别只在字段数量与按钮文案，
/// 做成两套界面会让维护成本翻倍而用户感知不到区别。
class LoginPage extends StatefulWidget {
  const LoginPage({super.key, required this.state});

  final AppState state;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  late final TextEditingController _user;
  final _pass = TextEditingController();
  final _pass2 = TextEditingController();
  bool _obscure = true;
  bool _submitting = false;

  bool get _needsSetup => widget.state.setup?.needsSetup ?? false;

  @override
  void initState() {
    super.initState();
    _user = TextEditingController(
      text: widget.state.setup?.defaultUsername ?? 'admin',
    );
  }

  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    _pass2.dispose();
    super.dispose();
  }

  bool get _canSubmit {
    if (_submitting) return false;
    if (_needsSetup) {
      return _pass.text.length >= 10 && _pass.text == _pass2.text;
    }
    return _user.text.trim().isNotEmpty && _pass.text.isNotEmpty;
  }

  /// 表单里任一输入变化都要重建，否则按钮的可用态会停在首次构建时的判断上
  /// ——表现是「密码已经填了，按钮还是灰的，点不动」。
  /// 只在 `_submitting` 时 setState 是漏掉这一点的典型写法。
  void _onFieldChanged() {
    if (mounted) setState(() {});
  }

  /// 两次输入不一致要提前说，不要等提交后才报错。
  String? get _inlineHint {
    if (!_needsSetup) return null;
    if (_pass.text.isEmpty) return null;
    if (_pass.text.length < 10) return '密码至少 10 位';
    if (_pass2.text.isNotEmpty && _pass.text != _pass2.text) return '两次输入不一致';
    return null;
  }

  Future<void> _submit() async {
    if (!_canSubmit) return;
    setState(() => _submitting = true);
    if (_needsSetup) {
      await widget.state.createFirstAccount(
        username: _user.text.trim(),
        password: _pass.text,
        timeZone: widget.state.meta?.timeZone ?? 'Asia/Shanghai',
      );
    } else {
      await widget.state.login(_user.text.trim(), _pass.text);
    }
    if (mounted) setState(() => _submitting = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTheme.of(context);
    final c = t.colors;
    final wide = MediaQuery.sizeOf(context).width >= 780;
    final error = widget.state.lastError;
    final host = widget.state.baseUrl?.value ?? '';

    final intro = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const BrandMark(size: 28),
        const SizedBox(height: Space.x4),
        Text(_needsSetup ? '初始化' : '登录', style: Type.label(c)),
        const SizedBox(height: Space.x3),
        Text(
          _needsSetup ? '创建账号' : '进入清单',
          style: wide ? Type.displayLarge(c) : Type.displayMedium(c),
        ),
        const SizedBox(height: Space.x4),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Text(
            _needsSetup
                ? '实例的第一位使用者。密码至少 10 位。'
                : '登录后，各设备看到的是同一份清单。',
            style: Type.bodyDim(c),
          ),
        ),
        const SizedBox(height: Space.x5),
        // 实例地址是这一屏唯一需要「确认没连错」的信息，用等宽字标出来。
        Row(
          children: [
            Icon(Icons.dns_outlined, size: 13, color: c.ink4),
            const SizedBox(width: Space.x1),
            Flexible(
              child: Text(
                host,
                style: Type.tiny(c).copyWith(color: c.ink4, fontFeatures: const []),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ],
    );

    final form = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        LineField(
          controller: _user,
          label: '用户名',
          enabled: !_submitting && !_needsSetup,
          textInputAction: TextInputAction.next,
          autofocus: false,
          onChanged: (_) => _onFieldChanged(),
        ),
        const SizedBox(height: Space.x4),
        LineField(
          controller: _pass,
          label: '密码',
          obscure: _obscure,
          enabled: !_submitting,
          autofocus: _needsSetup,
          textInputAction: _needsSetup ? TextInputAction.next : TextInputAction.go,
          onChanged: (_) => _onFieldChanged(),
          onSubmitted: (_) => _needsSetup ? null : _submit(),
          trailing: _PeekButton(
            label: _obscure ? '显示' : '隐藏',
            onTap: () => setState(() => _obscure = !_obscure),
          ),
        ),
        if (_needsSetup) ...[
          const SizedBox(height: Space.x4),
          LineField(
            controller: _pass2,
            label: '再输一遍',
            obscure: _obscure,
            enabled: !_submitting,
            textInputAction: TextInputAction.go,
            onChanged: (_) => _onFieldChanged(),
            onSubmitted: (_) => _submit(),
          ),
        ],
        if (_inlineHint != null) ...[
          const SizedBox(height: Space.x3),
          Text(_inlineHint!, style: Type.tiny(c).copyWith(color: c.warn)),
        ],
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
          label: _submitting
              ? '请稍候'
              : _needsSetup
                  ? '创建并进入'
                  : '进入',
          busy: _submitting,
          enabled: _canSubmit,
          onTap: _submit,
        ),
        const SizedBox(height: Space.x4),
        Align(
          alignment: Alignment.centerLeft,
          child: _TextAction(
            label: '换一个地址',
            onTap: widget.state.forgetInstance,
          ),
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

class _PeekButton extends StatelessWidget {
  const _PeekButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 32),
        padding: const EdgeInsets.symmetric(horizontal: Space.x2),
        foregroundColor: c.ink3,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.sm)),
      ),
      child: Text(label, style: Type.tiny(c).copyWith(color: c.ink3)),
    );
  }
}

/// 文字型操作。用于「换一个地址」这类低频、非主路径的动作。
class _TextAction extends StatefulWidget {
  const _TextAction({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  State<_TextAction> createState() => _TextActionState();
}

class _TextActionState extends State<_TextAction> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: Space.x1),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: _hover ? c.ink3 : Colors.transparent,
                width: 1,
              ),
            ),
          ),
          child: Text(widget.label, style: Type.small(c)),
        ),
      ),
    );
  }
}
