import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/app_state.dart';
import '../../app/home_shell.dart';
import '../../app/toast.dart';
import '../../data/api_client.dart';
import '../../data/update_check.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';
import '../../platform/startup_manager.dart';
import '../connect/connect_page.dart';
import '../trash/trash_page.dart';

/// 设置。
///
/// 只有真正会被使用的项：外观、时区、首页逾期条数、实例信息、退出。
/// 不做「通知开关」这类还没有实现能力的假开关——那比没有更糟。
class SettingsView extends StatefulWidget {
  const SettingsView({super.key, required this.state, required this.toast});

  final AppState state;
  final ToastCenter toast;

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  late final TextEditingController _tz;
  late final TextEditingController _mirror;
  bool _savingTz = false;
  bool _savingMirror = false;

  @override
  void initState() {
    super.initState();
    _tz = TextEditingController(text: widget.state.timeZone);
    _mirror = TextEditingController(text: widget.state.updateMirror);
    // 检查更新是异步状态（updateInfo / updateChecking），需要跟随 state 重建。
    widget.state.addListener(_onState);
    // 开机自启动状态以系统为准：每次进设置页顺手读一次，用户在任务管理器
    // 里改了状态再回到这里能看到真实值。不支持的平台不调通道。
    if (widget.state.startup.supported) {
      widget.state.loadStartupStatus();
    }
  }

  void _onState() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.state.removeListener(_onState);
    _tz.dispose();
    _mirror.dispose();
    super.dispose();
  }

  /// 保存 GitHub 加速源。空串表示直连官方地址。
  Future<void> _saveMirror() async {
    final ok = await widget.state.setUpdateMirror(_mirror.text);
    if (!mounted) return;
    if (!ok) {
      widget.toast.error('加速源地址不合法，需形如 https://example.com/');
      return;
    }
    _mirror.text = widget.state.updateMirror;
    widget.toast.success(widget.state.updateMirror.isEmpty ? '已改为直连 GitHub' : '加速源已保存');
    setState(() {});
  }

  /// 打开面板里的链接（Release 页面）。打不开时提示而不是静默。
  Future<void> _openLink(String? url) async {
    final uri = url == null ? null : Uri.tryParse(url);
    if (uri == null) return;
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && mounted) widget.toast.error('打不开链接：$url');
    } catch (_) {
      if (mounted) widget.toast.error('打不开链接：$url');
    }
  }

  Future<void> _saveTz() async {
    final tz = _tz.text.trim();
    if (tz.isEmpty || tz == widget.state.timeZone) return;
    setState(() => _savingTz = true);
    try {
      await widget.state.setTimeZone(tz);
      if (!mounted) return;
      widget.toast.success('时区已更新');
    } catch (e) {
      if (!mounted) return;
      widget.toast.error(e.toString());
    } finally {
      if (mounted) setState(() => _savingTz = false);
    }
  }

  Future<void> _confirmLogout() async {
    final c = AppTheme.of(context).colors;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: c.surface,
        title: Text('退出登录？', style: Type.title(c)),
        content: Text('本机会话会被清除，任务数据仍在实例里。', style: Type.small(c)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text('取消', style: Type.small(c)),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text('退出', style: Type.small(c).copyWith(color: c.danger)),
          ),
        ],
      ),
    );
    if (ok == true) await widget.state.logout();
  }

  Future<void> _changePassword() async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => _PasswordDialog(state: widget.state),
    );
    if (changed == true && mounted) {
      widget.toast.success('密码已修改，其他设备需要重新登录');
    }
  }

  Future<void> _confirmForget() async {
    final c = AppTheme.of(context).colors;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: c.surface,
        title: Text('切换实例？', style: Type.title(c)),
        content: Text(
          '退出当前实例并移除本机提醒，下次需重新输入地址。',
          style: Type.small(c),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text('取消', style: Type.small(c)),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text('切换', style: Type.small(c).copyWith(color: c.danger)),
          ),
        ],
      ),
    );
    if (ok == true) await widget.state.forgetInstance();
  }

  /// 切换开机自启动。状态以系统回报为准，不本地猜测。
  Future<void> _toggleStartup(bool enable) async {
    if (widget.state.startupBusy) return;
    final status = await widget.state.setStartupEnabled(enable);
    if (!mounted) return;
    switch (status) {
      case StartupStatus.enabled:
        widget.toast.success('已开启开机自启动');
      case StartupStatus.disabled:
        widget.toast.success('已关闭开机自启动');
      case StartupStatus.disabledByUser:
        widget.toast.error('系统里曾关掉过，请到「设置 → 应用 → 启动」手动开启');
      case StartupStatus.disabledByPolicy:
        widget.toast.error('开机自启动被系统策略禁用');
      case StartupStatus.unsupported:
        widget.toast.error('当前运行方式不支持开机自启动');
      case StartupStatus.unavailable:
        widget.toast.error('读取不到开机自启动状态');
    }
  }

  /// 开启前先确认：用户得知道我们会往他的系统日历里写东西。
  Future<void> _toggleCalendar() async {
    if (widget.state.calendarSyncEnabled) {
      await widget.state.setCalendarSync(false);
      if (mounted) widget.toast.success('已关闭日历同步');
      return;
    }

    final c = AppTheme.of(context).colors;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: c.surface,
        title: Text('同步到系统日历？', style: Type.title(c)),
        content: Text(
          '会创建一个「待办」专用日历，把未来 30 天有排期的任务写进去。'
          '只写这个日历，不动你其它日历。关闭时会删掉它。',
          style: Type.small(c),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text('取消', style: Type.small(c)),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text('开启', style: Type.small(c)),
          ),
        ],
      ),
    );
    if (ok != true) return;

    final enabled = await widget.state.setCalendarSync(true);
    if (!mounted) return;
    if (enabled) {
      widget.toast.success('已开始同步到系统日历');
    } else {
      widget.toast.error('没有日历权限，同步未开启');
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final width = MediaQuery.sizeOf(context).width;
    final pad = width >= 1200 ? Space.x9 : (width >= 700 ? Space.x6 : Space.x4);
    final meta = widget.state.meta;
    final account = widget.state.account;
    final notifications = widget.state.notifications;

    return ListView(
      padding: EdgeInsets.fromLTRB(pad, Space.x8, pad, kBottomInset(context)),
      children: [
        Text('设置', style: Type.label(c)),
        const SizedBox(height: Space.x2),
        Text('外观与偏好', style: Type.displayMedium(c)),
        const SizedBox(height: Space.x7),

        // --- 主题 ---
        _Block(
          label: '主题',
          hint: '同时保存在本机和服务端',
          colors: c,
          child: _SegmentedRow(
            options: const [('浅色', ThemeMode.light), ('深色', ThemeMode.dark), ('跟随系统', ThemeMode.system)],
            value: widget.state.themeMode,
            onChanged: (v) => widget.state.setThemeMode(v),
            colors: c,
          ),
        ),

        // --- 时区 ---
        _Block(
          label: '时区',
          hint: '日期与提醒按此时区',
          colors: c,
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _tz,
                  style: Type.small(c).copyWith(fontFeatures: const []),
                  onSubmitted: (_) => _saveTz(),
                  decoration: InputDecoration(
                    hintText: 'Asia/Shanghai',
                    hintStyle: Type.small(c).copyWith(color: c.ink4),
                    border: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
                    enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
                    focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.ink)),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: Space.x1),
                  ),
                ),
              ),
              const SizedBox(width: Space.x3),
              GhostButton(
                label: _savingTz ? '保存中' : '保存',
                enabled: !_savingTz && _tz.text.trim() != widget.state.timeZone,
                onTap: _saveTz,
              ),
            ],
          ),
        ),

        // --- 逾期条数 ---
        _Block(
          label: '首页逾期条数',
          hint: '超出部分从「查看全部」进入',
          colors: c,
          child: Row(
            children: [
              _SmallStep(
                icon: Icons.remove_rounded,
                onTap: () => widget.state.setOverdueLimit(
                  ((account?.preferences.overdueLimit ?? 10) - 5).clamp(0, 200),
                ),
              ),
              SizedBox(
                width: 56,
                child: Text(
                  '${account?.preferences.overdueLimit ?? 10}',
                  textAlign: TextAlign.center,
                  style: Type.numeral(c).copyWith(fontSize: 22),
                ),
              ),
              _SmallStep(
                icon: Icons.add_rounded,
                onTap: () => widget.state.setOverdueLimit(
                  ((account?.preferences.overdueLimit ?? 10) + 5).clamp(0, 200),
                ),
              ),
            ],
          ),
        ),

        // --- 实例信息 ---
        Container(
          margin: const EdgeInsets.only(top: Space.x5),
          padding: const EdgeInsets.only(top: Space.x4),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: c.ink4)),
          ),
          child: Column(
            children: [
              _InfoRow(label: '服务地址', value: widget.state.baseUrl?.value ?? '', colors: c),
              _InfoRow(
                label: '客户端版本',
                value: widget.state.clientVersion ?? '—',
                colors: c,
              ),
              _InfoRow(label: '实例版本', value: meta?.version ?? '—', colors: c),
              _InfoRow(label: 'API 版本', value: meta?.apiVersion ?? '—', colors: c),
              _InfoRow(label: '账号', value: account?.username ?? '', colors: c),
              _InfoRow(
                label: 'Office 预览',
                value: meta?.officePreview == true ? '可用' : '不支持，仅下载',
                colors: c,
              ),
              _InfoRow(
                label: '本机通知',
                value: _notificationStatusOf(widget.state),
                colors: c,
              ),
              _InfoRow(
                label: '系统日历',
                value: _calendarStatusOf(widget.state),
                colors: c,
              ),
            ],
          ),
        ),

        // --- 开机自启动（仅 Windows） ---
        // 放在实例信息下面、检查更新上面：属于本机行为偏好。
        // 只在平台支持时出现——不给点了只会报错的开关。
        if (widget.state.startup.supported) ...[
          const SizedBox(height: Space.x5),
          _StartupBlock(
            state: widget.state,
            colors: c,
            onToggle: _toggleStartup,
            onOpenSettings: () => _openLink('ms-settings:startupapps'),
          ),
        ],

        // --- 关闭窗口时（仅 Windows，托盘） ---
        // 和开机自启动一样属于本机行为偏好，紧挨着放。
        if (widget.state.tray.supported) ...[
          const SizedBox(height: Space.x5),
          _TrayBlock(state: widget.state, colors: c),
        ],

        const SizedBox(height: Space.x6),
        // --- 检查更新 ---
        // 放在实例信息下面：它是「关于这个客户端」的补充，不是高频操作。
        // 检查是手动触发的（点「检查更新」），不在打开设置页时自动打网络——
        // 自建实例的常见场景是内网，没必要每次进设置都等一次可能超时的请求。
        _UpdateBlock(
          state: widget.state,
          colors: c,
          mirrorController: _mirror,
          savingMirror: _savingMirror,
          onSaveMirror: () async {
            setState(() => _savingMirror = true);
            await _saveMirror();
            if (mounted) setState(() => _savingMirror = false);
          },
          onOpenLink: _openLink,
          onCheck: () => widget.state.checkForUpdate(force: true),
        ),
        const SizedBox(height: Space.x6),
        // 回收站放设置里而不是主导航：低频补救操作，日常不需要看到，
        // 但必须可达——误删后找不到恢复入口，用户只能去服务端改库。
        _SettingRow(
          label: '回收站',
          hint: '恢复误删的任务',
          colors: c,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                backgroundColor: c.paper,
                body: SafeArea(
                  bottom: false,
                  child: TrashPage(state: widget.state, toast: widget.toast),
                ),
              ),
            ),
          ),
        ),
        _SettingRow(
          label: '修改密码',
          hint: '需要当前密码，改后其他设备会被登出',
          colors: c,
          onTap: _changePassword,
        ),

        if (notifications.available) ...[
          const SizedBox(height: Space.x4),
          Wrap(
            spacing: Space.x2,
            runSpacing: Space.x2,
            children: [
              if (!notifications.granted)
                GhostButton(
                  label: notifications.androidChannelBlocked ? '通知设置' : '允许通知',
                  onTap: () async {
                    await notifications.requestPermissions();
                    if (mounted) await widget.state.syncReminders();
                  },
                ),
              if (notifications.granted && notifications.supportsAndroidSettings &&
                  !notifications.exactAlarmAllowed)
                GhostButton(
                  label: '允许准点提醒',
                  onTap: () async {
                    await notifications.requestExactAlarms();
                    if (mounted) await widget.state.syncReminders();
                  },
                ),
              if (notifications.granted)
                GhostButton(
                  label: widget.state.reminderSyncFailed ? '重试提醒同步' : '同步提醒',
                  onTap: widget.state.syncReminders,
                ),
            ],
          ),
        ],

        // 系统日历同步。只有平台支持才显示，不给点了会报错的按钮。
        //
        // 用 Row 而不是 Wrap：Wrap 会把单个子项拉到整行宽度，
        // 而 GhostButton 的可点区域只有文字那一小块（内部 Row 是
        // MainAxisSize.min），于是按钮看起来占满一行、实际只有左侧
        // 一小段能点。Align 收窄后边界与视觉一致。
        if (widget.state.calendar.supported) ...[
          const SizedBox(height: Space.x4),
          Wrap(
            spacing: Space.x2,
            runSpacing: Space.x2,
            children: [
              Align(
                widthFactor: 1,
                heightFactor: 1,
                child: GhostButton(
                  label: widget.state.calendarSyncEnabled ? '关闭日历同步' : '同步到系统日历',
                  danger: widget.state.calendarSyncEnabled,
                  onTap: _toggleCalendar,
                ),
              ),
              if (widget.state.calendarSyncEnabled)
                Align(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: GhostButton(
                    label: '立即同步',
                    onTap: widget.state.syncCalendar,
                  ),
                ),
            ],
          ),
        ],

        const SizedBox(height: Space.x7),
        Wrap(
          spacing: Space.x2,
          runSpacing: Space.x2,
          children: [
            GhostButton(label: '退出登录', onTap: _confirmLogout),
            GhostButton(label: '切换实例', danger: true, onTap: _confirmForget),
          ],
        ),
      ],
    );
  }
}

/// 修改密码对话框。
///
/// 三个输入框都必填：当前密码、新密码、再输一遍。新密码至少 10 位，
/// 与建号时的规则一致。当前密码错误（`account.password_mismatch`）是
/// 400 不是 401——留在对话框里让用户改正，不跳登录页。
class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({required this.state});

  final AppState state;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _again = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _again.dispose();
    super.dispose();
  }

  String? get _inlineHint {
    if (_next.text.isEmpty) return null;
    if (_next.text.length < 10) return '新密码至少 10 位';
    if (_again.text.isNotEmpty && _next.text != _again.text) return '两次输入不一致';
    return null;
  }

  bool get _canSubmit =>
      !_busy &&
      _current.text.isNotEmpty &&
      _next.text.length >= 10 &&
      _next.text == _again.text;

  Future<void> _submit() async {
    if (!_canSubmit) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.state.changePassword(
        currentPassword: _current.text,
        newPassword: _next.text,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = switch (e.code) {
          'account.password_mismatch' => '当前密码不正确',
          'account.password_too_short' => '新密码至少 10 位',
          'account.password_reused' => '新密码不能与当前密码相同',
          _ => e.message,
        };
      });
      if (e.isUnauthorized) await widget.state.handleUnauthorized();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return AlertDialog(
      backgroundColor: c.surface,
      title: Text('修改密码', style: Type.title(c)),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LineField(
              controller: _current,
              label: '当前密码',
              obscure: true,
              enabled: !_busy,
              onChanged: (_) => setState(() {}),
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: Space.x4),
            LineField(
              controller: _next,
              label: '新密码',
              obscure: true,
              enabled: !_busy,
              onChanged: (_) => setState(() {}),
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: Space.x4),
            LineField(
              controller: _again,
              label: '再输一遍',
              obscure: true,
              enabled: !_busy,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
              textInputAction: TextInputAction.done,
            ),
            if (_inlineHint != null) ...[
              const SizedBox(height: Space.x3),
              Text(_inlineHint!, style: Type.tiny(c).copyWith(color: c.warn)),
            ],
            if (_error != null) ...[
              const SizedBox(height: Space.x3),
              Text(_error!, style: Type.tiny(c).copyWith(color: c.danger)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: Text('取消', style: Type.small(c)),
        ),
        TextButton(
          onPressed: _canSubmit ? _submit : null,
          child: Text(_busy ? '修改中' : '修改', style: Type.small(c)),
        ),
      ],
    );
  }
}

class _Block extends StatelessWidget {
  const _Block({
    required this.label,
    required this.child,
    required this.colors,
    this.hint,
  });

  final String label;
  final String? hint;
  final Widget child;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.x5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(label, style: Type.label(c)),
              if (hint != null) ...[
                const SizedBox(width: Space.x3),
                Flexible(child: Text(hint!, style: Type.tiny(c).copyWith(color: c.ink4))),
              ],
            ],
          ),
          const SizedBox(height: Space.x2),
          child,
          const SizedBox(height: Space.x2),
          Container(height: 1, color: c.lineSoft),
        ],
      ),
    );
  }
}

class _SegmentedRow<T> extends StatelessWidget {
  const _SegmentedRow({
    required this.options,
    required this.value,
    required this.onChanged,
    required this.colors,
  });

  final List<(String, T)> options;
  final T value;
  final ValueChanged<T> onChanged;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(Radii.sm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final o in options)
            GestureDetector(
              onTap: () => onChanged(o.$2),
              child: AnimatedContainer(
                duration: Motion.hover,
                curve: Motion.settle,
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: Space.x4),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: value == o.$2 ? c.ink : Colors.transparent,
                  borderRadius: BorderRadius.circular(Radii.sm - 1),
                ),
                child: Text(
                  o.$1,
                  style: Type.tiny(c).copyWith(color: value == o.$2 ? c.paper : c.ink3),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SmallStep extends StatefulWidget {
  const _SmallStep({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  State<_SmallStep> createState() => _SmallStepState();
}

class _SmallStepState extends State<_SmallStep> {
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
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Radii.sm),
            border: Border.all(color: c.line),
            color: _hover ? c.paperSunk : Colors.transparent,
          ),
          child: Icon(widget.icon, size: 16, color: _hover ? c.ink : c.ink3),
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value, required this.colors});

  final String label;
  final String value;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.x2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 96, child: Text(label, style: Type.tiny(c))),
          Expanded(
            child: Text(
              value,
              style: Type.tiny(c).copyWith(color: c.ink2),
            ),
          ),
        ],
      ),
    );
  }
}

String _notificationStatusOf(AppState state) {
  final n = state.notifications;
  if (!n.available) return '不可用';
  if (n.androidChannelBlocked) return '任务提醒渠道已关闭';
  if (!n.granted) return '未授权';
  if (state.reminderSyncFailed) return '未能更新提醒';
  final count = state.scheduledCount;
  final base = count > 0 ? '已排 $count 条' : '暂无待提醒';
  return n.exactAlarmAllowed ? base : '$base（可能延后）';
}

/// 日历状态。区分「没开」「没权限」「同步失败」「已同步几条」，
/// 而不是一律显示「可用」——用户要靠这一行判断日历里为什么没内容。
String _calendarStatusOf(AppState state) {
  if (!state.calendar.supported) return '此平台不支持';
  if (!state.calendarSyncEnabled) return '未开启';
  final report = state.calendarReport;
  if (report == null) return '已开启';
  if (report.noPermission) return '没有日历权限';
  if (report.failures.isNotEmpty) return '同步失败（${report.failures.length} 条）';
  return '已同步 ${report.total} 条';
}

/// 与 [_InfoRow] 同一套排版，但整行可点。
class _SettingRow extends StatefulWidget {
  const _SettingRow({
    required this.label,
    required this.hint,
    required this.colors,
    required this.onTap,
  });

  final String label;
  final String hint;
  final AppColors colors;
  final VoidCallback onTap;

  @override
  State<_SettingRow> createState() => _SettingRowState();
}

class _SettingRowState extends State<_SettingRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: Motion.hover,
          curve: Motion.settle,
          padding: const EdgeInsets.symmetric(vertical: Space.x2, horizontal: Space.x1),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Radii.sm),
            color: _hover ? c.paperSunk : Colors.transparent,
          ),
          child: Row(
            children: [
              SizedBox(width: 96, child: Text(widget.label, style: Type.tiny(c))),
              Expanded(
                child: Text(widget.hint, style: Type.tiny(c).copyWith(color: c.ink2)),
              ),
              Icon(Icons.chevron_right_rounded, size: 16, color: c.ink4),
            ],
          ),
        ),
      ),
    );
  }
}

/// 开机自启动区块（仅 Windows）。
///
/// 状态来自系统（MSIX 的 StartupTask 或免安装版的 Run 注册表项），
/// 不另存本地开关：用户可能在任务管理器里关过，本地缓存的「开」会骗人。
/// 四类不可开启的原因各说各的，不把「被策略禁用」说成「点了没反应」。
class _StartupBlock extends StatelessWidget {
  const _StartupBlock({
    required this.state,
    required this.colors,
    required this.onToggle,
    required this.onOpenSettings,
  });

  final AppState state;
  final AppColors colors;
  final Future<void> Function(bool enable) onToggle;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final status = state.startupStatus;
    final busy = state.startupBusy;
    final enabled = status == StartupStatus.enabled;
    final statusText = switch (status) {
      StartupStatus.enabled => '已开启，登录 Windows 后自动启动',
      StartupStatus.disabled => '未开启，登录后不会自动启动',
      StartupStatus.disabledByUser => '已在系统设置里关闭，需手动重新开启',
      StartupStatus.disabledByPolicy => '被系统策略禁用，无法从应用内开启',
      StartupStatus.unsupported => '当前运行方式不支持开机自启动',
      StartupStatus.unavailable => '暂时读不到状态',
      null => '读取中…',
    };
    // 用户关掉的（disabledByUser）不能从应用内开启：Windows 不允许绕过
    // 用户选择，RequestEnableAsync 会原样返回 DisabledByUser。
    final canToggle = !busy &&
        (status == StartupStatus.enabled || status == StartupStatus.disabled);

    return Container(
      padding: const EdgeInsets.only(top: Space.x4),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.lineSoft)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('开机自启动', style: Type.label(c)),
              const SizedBox(width: Space.x3),
              Expanded(
                child: Text(statusText, style: Type.tiny(c).copyWith(color: c.ink4)),
              ),
            ],
          ),
          const SizedBox(height: Space.x3),
          Wrap(
            spacing: Space.x2,
            runSpacing: Space.x2,
            children: [
              if (canToggle)
                Align(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: GhostButton(
                    label: busy
                        ? '处理中…'
                        : (enabled ? '关闭开机自启动' : '开启开机自启动'),
                    danger: enabled,
                    onTap: () => onToggle(!enabled),
                  ),
                ),
              if (status == StartupStatus.disabledByUser)
                Align(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: GhostButton(
                    label: '打开系统设置',
                    icon: Icons.open_in_new_rounded,
                    onTap: onOpenSettings,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 关闭窗口时的行为（仅 Windows，托盘）。
///
/// 默认「隐藏到托盘」：托盘常驻应用图标，关闭按钮不退出程序。
/// 选「直接退出」则关闭按钮按普通窗口处理。偏好落盘在本机。
class _TrayBlock extends StatelessWidget {
  const _TrayBlock({required this.state, required this.colors});

  final AppState state;
  final AppColors colors;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    return Container(
      padding: const EdgeInsets.only(top: Space.x4),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.lineSoft)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('关闭窗口时', style: Type.label(c)),
              const SizedBox(width: Space.x3),
              Expanded(
                child: Text(
                  '托盘图标常驻任务栏通知区域，左键单击重新打开',
                  style: Type.tiny(c).copyWith(color: c.ink4),
                ),
              ),
            ],
          ),
          const SizedBox(height: Space.x3),
          _SegmentedRow<bool>(
            options: const [('隐藏到托盘', true), ('直接退出', false)],
            value: state.closeToTray,
            onChanged: (v) => state.setCloseToTray(v),
            colors: c,
          ),
        ],
      ),
    );
  }
}

/// 检查更新区块。
///
/// 三条设计取舍（与 ToDoListCloud 的更新面板口径一致）：
///   1. **四态如实说**：有新版本 / 已是最新 / 预发布尚无对应正式版 / 查不到，
///      各说各的，不把「连不上」说成「已是最新」。预发布遇到同基础版本或
///      更新的正式版报「有新版本」，不是 unsupported。
///   2. **不在打开设置页时自动查**：点「检查更新」才发起请求。自建场景
///      常在内网，Github 不通时不该让人每次进设置都等一次超时。
///   3. **加速源可配置**：国内直连 api.github.com 经常失败，填一个镜像前缀
///      （如 `https://gh-proxy.com/`）即可走镜像。
class _UpdateBlock extends StatelessWidget {
  const _UpdateBlock({
    required this.state,
    required this.colors,
    required this.mirrorController,
    required this.savingMirror,
    required this.onSaveMirror,
    required this.onOpenLink,
    required this.onCheck,
  });

  final AppState state;
  final AppColors colors;
  final TextEditingController mirrorController;
  final bool savingMirror;
  final Future<void> Function() onSaveMirror;
  final Future<void> Function(String? url) onOpenLink;
  final Future<UpdateInfo> Function() onCheck;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final info = state.updateInfo;
    final checking = state.updateChecking;
    final current = state.clientVersion ?? '—';
    final mirror = state.updateMirror;

    return Container(
      margin: const EdgeInsets.only(top: Space.x4),
      padding: const EdgeInsets.only(top: Space.x4),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.lineSoft)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('检查更新', style: Type.label(c)),
              const SizedBox(width: Space.x3),
              Text('当前 $current', style: Type.tiny(c).copyWith(color: c.ink4)),
            ],
          ),
          const SizedBox(height: Space.x3),
          if (info == null)
            Text(
              '点击检查是否有新的正式版本。',
              style: Type.small(c).copyWith(color: c.ink3),
            )
          else
            _updateResult(info, c),
          const SizedBox(height: Space.x3),
          Wrap(
            spacing: Space.x2,
            runSpacing: Space.x2,
            children: [
              Align(
                widthFactor: 1,
                heightFactor: 1,
                child: GhostButton(
                  label: checking ? '检查中…' : '检查更新',
                  icon: Icons.refresh_rounded,
                  enabled: !checking,
                  onTap: () async {
                    await onCheck();
                  },
                ),
              ),
              if (info?.status == UpdateStatus.update && info?.releaseUrl != null)
                Align(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: GhostButton(
                    label: '打开 Release 页面',
                    icon: Icons.open_in_new_rounded,
                    onTap: () => onOpenLink(info!.releaseUrl),
                  ),
                ),
              if (info != null && info.releasesUrl != null && info.status != UpdateStatus.update)
                Align(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: GhostButton(
                    label: '查看发行历史',
                    icon: Icons.history_rounded,
                    onTap: () => onOpenLink(info.releasesUrl),
                  ),
                ),
            ],
          ),
          const SizedBox(height: Space.x4),
          // 加速源
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 96,
                child: Text('加速源', style: Type.tiny(c)),
              ),
              Expanded(
                child: TextField(
                  controller: mirrorController,
                  style: Type.small(c).copyWith(fontFeatures: const []),
                  enabled: !savingMirror,
                  onSubmitted: (_) => onSaveMirror(),
                  decoration: InputDecoration(
                    hintText: '留空直连 github.com，可填 https://gh-proxy.com/',
                    hintStyle: Type.small(c).copyWith(color: c.ink4),
                    border: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
                    enabledBorder: UnderlineInputBorder(
                      borderSide: BorderSide(color: c.line),
                    ),
                    focusedBorder: UnderlineInputBorder(
                      borderSide: BorderSide(color: c.ink),
                    ),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: Space.x1),
                  ),
                ),
              ),
              const SizedBox(width: Space.x3),
              GhostButton(
                label: savingMirror ? '保存中' : '保存',
                enabled: !savingMirror,
                onTap: onSaveMirror,
              ),
            ],
          ),
          const SizedBox(height: Space.x2),
          Text(
            mirror.isEmpty
                ? '当前直连 GitHub。国内访问慢可填镜像前缀（如 https://gh-proxy.com/）。'
                : '请求地址：$mirror + api.github.com',
            style: Type.tiny(c).copyWith(color: c.ink4),
          ),
        ],
      ),
    );
  }

  Widget _updateResult(UpdateInfo info, AppColors c) {
    final headline = info.headline;
    final color = switch (info.status) {
      UpdateStatus.update => c.accent,
      UpdateStatus.latest => c.ok,
      UpdateStatus.unsupported => c.warn,
      UpdateStatus.unavailable => c.ink3,
    };
    final cur = info.current.isEmpty ? '—' : info.current;
    final detail = switch (info.status) {
      UpdateStatus.update =>
        '上游 ${info.latest}，当前 $cur。${info.checkedAt != null ? '检查于 ${_fmt(info.checkedAt!)}。' : ''}',
      UpdateStatus.latest =>
        '上游 ${info.latest ?? '—'}，当前 $cur，无需更新。${info.checkedAt != null ? '检查于 ${_fmt(info.checkedAt!)}。' : ''}',
      UpdateStatus.unsupported =>
        '预发布构建还没有对应的正式版${info.latest != null ? '（上游最新正式版 ${info.latest}）' : ''}。',
      UpdateStatus.unavailable => '没连上 GitHub 或查不到正式版本，可在下方填加速源后重试。',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(headline, style: Type.title(c).copyWith(color: color, fontSize: 15)),
        const SizedBox(height: Space.x1),
        Text(detail, style: Type.small(c).copyWith(color: c.ink2)),
        if (info.notes != null && info.notes!.isNotEmpty) ...[
          const SizedBox(height: Space.x2),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: Space.x3, vertical: Space.x2),
            decoration: BoxDecoration(
              color: c.paperSunk,
              borderRadius: BorderRadius.circular(Radii.sm),
            ),
            child: Text(
              info.notes!,
              style: Type.tiny(c).copyWith(color: c.ink2, height: 1.6),
            ),
          ),
        ],
      ],
    );
  }

  static String _fmt(DateTime d) {
    final l = d.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${l.month}月${l.day}日 ${two(l.hour)}:${two(l.minute)}';
  }
}
