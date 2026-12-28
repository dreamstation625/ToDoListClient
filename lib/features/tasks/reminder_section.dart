import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/toast.dart';
import '../../data/api_client.dart';
import '../../data/datetime.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';

/// 任务详情里的提醒区。
///
/// 这一块的核心不是「能不能建规则」，而是**把「为什么不会响」说清楚**。
/// 后端把规则和派生信息分开给：
///   - `fire.nextFireAt` 有值 → 会响；
///   - `fire.skipReason` 非空 → **有规则但不会响**（任务没排期、规则停用）。
///
/// 如果界面只显示「没有提醒」，用户设了提醒却收不到，就再也查不出原因了。
/// 所以每行都要把状态摆在明面上，skipReason 用警告色。
class ReminderSection extends StatefulWidget {
  const ReminderSection({
    super.key,
    required this.state,
    required this.toast,
    required this.taskId,
  });

  final AppState state;
  final ToastCenter toast;
  final String taskId;

  @override
  State<ReminderSection> createState() => _ReminderSectionState();
}

class _ReminderSectionState extends State<ReminderSection> {
  List<Reminder> _items = const [];
  List<ReminderJob> _jobs = const [];
  bool _jobsOpen = false;
  bool _jobsLoading = false;
  bool _loading = true;
  String? _error;
  String? _busyId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.state.api.reminders(widget.taskId);
      if (!mounted) return;
      setState(() {
        _items = list;
        _loading = false;
      });
      if (_jobsOpen) await _loadJobs();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      setState(() {
        _loading = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _create() async {
    final input = await _ReminderDialog.show(context, existing: null);
    if (input == null) return;
    try {
      await widget.state.api.createReminder(
        widget.taskId,
        triggerKind: input.kind,
        channels: input.channels,
        offsetMinutes: input.offsetMinutes,
        atLocal: input.atLocal,
        enabled: input.enabled,
      );
      unawaited(widget.state.syncReminders());
      if (!mounted) return;
      widget.toast.success('已添加提醒');
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    }
  }

  Future<void> _edit(Reminder r) async {
    final input = await _ReminderDialog.show(context, existing: r);
    if (input == null) return;
    setState(() => _busyId = r.id);
    try {
      await widget.state.api.patchReminder(
        r.id,
        triggerKind: input.kind,
        channels: input.channels,
        version: r.version,
        offsetMinutes: input.offsetMinutes,
        atLocal: input.atLocal,
        enabled: input.enabled,
      );
      unawaited(widget.state.syncReminders());
      if (!mounted) return;
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  /// 开关。走完整替换（triggerKind/channels 一并回传），
  /// 因为后端是完整替换语义，只传 enabled 会清掉其他字段。
  Future<void> _toggle(Reminder r) async {
    setState(() => _busyId = r.id);
    try {
      await widget.state.api.patchReminder(
        r.id,
        triggerKind: r.triggerKind,
        channels: r.channels,
        version: r.version,
        offsetMinutes: r.offsetMinutes,
        atLocal: r.atLocal,
        enabled: !r.enabled,
      );
      unawaited(widget.state.syncReminders());
      if (!mounted) return;
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  /// 「延后」：临时忽略到明天 09:00（与 Web 版一致）。
  ///
  /// 这个动作不动规则本身也不动 version：两台设备先后点延后不该冲突。
  /// 延后期间服务端不排作业，本机同步也要跳过（见 AppState 里的过滤）。
  Future<void> _snooze(Reminder r) async {
    final now = DateTime.now();
    final until = DateTime(now.year, now.month, now.day + 1, 9);
    setState(() => _busyId = r.id);
    try {
      await widget.state.api.snoozeReminder(r.id, until: until);
      unawaited(widget.state.syncReminders());
      if (!mounted) return;
      if (_jobsOpen) await _loadJobs();
      await _load();
      if (mounted) widget.toast.success('已延后到明天 09:00');
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _cancelSnooze(Reminder r) async {
    setState(() => _busyId = r.id);
    try {
      await widget.state.api.snoozeReminder(r.id);
      unawaited(widget.state.syncReminders());
      if (!mounted) return;
      await _load();
      if (mounted) widget.toast.success('已取消延后');
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _loadJobs() async {
    setState(() {
      _jobsLoading = true;
      _jobsOpen = true;
    });
    try {
      final list = await widget.state.api.reminderJobs(widget.taskId);
      if (!mounted) return;
      setState(() {
        _jobs = list;
        _jobsLoading = false;
      });
    } catch (_) {
      // 发送历史拉不到不该影响提醒本身的增删。
      if (!mounted) return;
      setState(() {
        _jobs = const [];
        _jobsLoading = false;
      });
    }
  }

  /// 展开时重取一次（期间可能有新的投递），收起只是本地折叠。
  void _toggleJobs() {
    if (_jobsOpen) {
      setState(() => _jobsOpen = false);
    } else {
      _loadJobs();
    }
  }

  Future<void> _delete(Reminder r) async {
    setState(() => _busyId = r.id);
    try {
      await widget.state.api.deleteReminder(r.id, version: r.version);
      unawaited(widget.state.syncReminders());
      if (!mounted) return;
      setState(() => _items = _items.where((x) => x.id != r.id).toList());
      widget.toast.success('已删除提醒');
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('提醒', style: Type.label(c)),
            if (_items.isNotEmpty) ...[
              const SizedBox(width: Space.x2),
              Text('${_items.length}', style: Type.tiny(c).copyWith(color: c.ink4)),
            ],
            const Spacer(),
            _LinkButton(label: '添加', icon: Icons.add_rounded, onTap: _create),
          ],
        ),
        if (_loading)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.x2),
            child: Text('读取提醒…', style: Type.tiny(c).copyWith(color: c.ink4)),
          )
        else if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.x2),
            child: Row(
              children: [
                Expanded(child: Text(_error!, style: Type.tiny(c).copyWith(color: c.danger))),
                _LinkButton(label: '重试', onTap: _load),
              ],
            ),
          )
        else if (_items.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: Space.x2),
            child: Text('还没有提醒。', style: Type.tiny(c).copyWith(color: c.ink4)),
          )
        else
          for (final r in _items)
            _ReminderRow(
              reminder: r,
              busy: _busyId == r.id,
              onToggle: () => _toggle(r),
              onEdit: () => _edit(r),
              onDelete: () => _delete(r),
              onSnooze: () => _snooze(r),
              onCancelSnooze: () => _cancelSnooze(r),
            ),
        if (_items.isNotEmpty) ...[
          const SizedBox(height: Space.x2),
          GestureDetector(
            onTap: _toggleJobs,
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.x1),
              child: Text(
                _jobsOpen ? '收起发送记录' : '查看发送记录',
                style: Type.tiny(c).copyWith(color: c.ink3),
              ),
            ),
          ),
          if (_jobsOpen) _jobsBlock(c),
        ],
      ],
    );
  }

  Widget _jobsBlock(AppColors c) {
    if (_jobsLoading) {
      return Padding(
        padding: const EdgeInsets.only(top: Space.x1),
        child: Text('读取发送记录…', style: Type.tiny(c).copyWith(color: c.ink4)),
      );
    }
    if (_jobs.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: Space.x1),
        child: Text('还没有发送记录。', style: Type.tiny(c).copyWith(color: c.ink4)),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: Space.x1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final j in _jobs)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    j.state.label,
                    style: Type.tiny(c).copyWith(
                      color: switch (j.state) {
                        ReminderJobState.sent => c.ok,
                        ReminderJobState.failed => c.danger,
                        ReminderJobState.canceled => c.warn,
                        _ => c.ink3,
                      },
                    ),
                  ),
                  const SizedBox(width: Space.x2),
                  Expanded(
                    child: Text(
                      [
                        channelLabel(j.channel),
                        if (j.fireAt != null)
                          '${relativeDay(isoDate(j.fireAt!))} ${clockTime(j.fireAt!)}',
                        if (j.attempts > 1) '第 ${j.attempts} 次',
                        if (j.isNudge) '逾期催办',
                      ].join(' · '),
                      style: Type.tiny(c).copyWith(color: c.ink4),
                    ),
                  ),
                  if (j.lastError != null)
                    Flexible(
                      child: Text(
                        j.lastError!,
                        style: Type.tiny(c).copyWith(color: c.danger),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ReminderRow extends StatefulWidget {
  const _ReminderRow({
    required this.reminder,
    required this.busy,
    required this.onToggle,
    required this.onEdit,
    required this.onDelete,
    required this.onSnooze,
    required this.onCancelSnooze,
  });

  final Reminder reminder;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onSnooze;
  final VoidCallback onCancelSnooze;

  @override
  State<_ReminderRow> createState() => _ReminderRowState();
}

class _ReminderRowState extends State<_ReminderRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final r = widget.reminder;

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: Motion.hover,
        curve: Motion.settle,
        color: _hover ? c.paperSunk : Colors.transparent,
        padding: const EdgeInsets.symmetric(vertical: Space.x2, horizontal: Space.x1),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 停用的规则整体压暗，但内容仍可读——用户需要知道
            // 「这条还在，只是关了」。
            Opacity(
              opacity: r.enabled ? 1 : 0.5,
              child: Icon(
                r.enabled ? Icons.notifications_active_outlined : Icons.notifications_off_outlined,
                size: 15,
                color: r.willFire ? c.ink3 : c.warn,
              ),
            ),
            const SizedBox(width: Space.x3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _describe(r),
                    style: Type.small(c).copyWith(color: r.enabled ? c.ink2 : c.ink3),
                  ),
                  const SizedBox(height: 2),
                  // 状态行。会响就说到点时间，不会响就说原因。
                  // 这是整个提醒功能里最容易被漏掉、也最影响可用性的一行。
                  //
                  // 延后优先于 nextFireAt：服务端算 fire 时不看 snoozedUntil，
                  // 延后中的规则仍会带一个 nextFireAt，照它显示会给人
                  // 「延后了但还会按原时刻响」的错觉。
                  if (!r.enabled)
                    Text('已停用', style: Type.tiny(c).copyWith(color: c.ink4))
                  else if (r.snoozedUntil != null && r.isSnoozed)
                    Text(
                      '已延后到 ${relativeDay(isoDate(r.snoozedUntil!))} ${clockTime(r.snoozedUntil!)}',
                      style: Type.tiny(c).copyWith(color: c.warn, height: 1.4),
                    )
                  else if (r.skipReason != null && r.skipReason!.isNotEmpty)
                    Text(
                      '不会响：${_skipReasonText(r.skipReason!)}',
                      style: Type.tiny(c).copyWith(color: c.warn, height: 1.4),
                    )
                  else if (r.nextFireAt != null)
                    Builder(builder: (context) {
                      // nextFireAt 可能是过去时刻（例如任务已完成、作业已投递，
                      // 但服务端还没来得及重排）。这时说「下次 昨天 19:30」
                      // 是错的——已经过去了，不会再有这一次。
                      final at = r.nextFireAt!;
                      final past = at.isBefore(DateTime.now());
                      return Text(
                        past
                            ? '已过期 · ${relativeDay(isoDate(at))} ${clockTime(at)}'
                            : '下次 ${relativeDay(isoDate(at))} ${clockTime(at)}',
                        style: Type.tiny(c).copyWith(color: past ? c.warn : c.ink4),
                      );
                    }),
                ],
              ),
            ),
            if (widget.busy)
              const Padding(
                padding: EdgeInsets.only(left: Space.x2),
                child: SizedBox(
                  width: 11,
                  height: 11,
                  child: CircularProgressIndicator(strokeWidth: 1.4),
                ),
              )
            else
              AnimatedOpacity(
                opacity: _hover ? 1 : 0.6,
                duration: Motion.hover,
                child: Row(
                  children: [
                    if (r.enabled)
                      _MiniAction(
                        icon: r.isSnoozed
                            ? Icons.notifications_paused_rounded
                            : Icons.snooze_rounded,
                        tooltip: r.isSnoozed ? '取消延后' : '延后到明天 09:00',
                        onTap: r.isSnoozed ? widget.onCancelSnooze : widget.onSnooze,
                        accent: r.isSnoozed,
                      ),
                    _MiniAction(
                      icon: r.enabled ? Icons.toggle_on_rounded : Icons.toggle_off_rounded,
                      tooltip: r.enabled ? '停用' : '启用',
                      onTap: widget.onToggle,
                      accent: r.enabled,
                    ),
                    _MiniAction(
                      icon: Icons.edit_outlined,
                      tooltip: '修改',
                      onTap: widget.onEdit,
                    ),
                    _MiniAction(
                      icon: Icons.close_rounded,
                      tooltip: '删除',
                      onTap: widget.onDelete,
                      danger: true,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 把规则说成人话。
  static String _describe(Reminder r) {
    final base = switch (r.triggerKind) {
      TriggerKind.beforeStart => '开始前 ${_offset(r.offsetMinutes)}',
      TriggerKind.beforeEnd => '截止前 ${_offset(r.offsetMinutes)}',
      TriggerKind.atTime => _atText(r.atLocal),
    };
    final ch = r.channels.map(channelLabel).join('、');
    return ch.isEmpty ? base : '$base · $ch';
  }

  static String _offset(int? m) {
    if (m == null) return '未设置';
    if (m == 0) return '准时';
    if (m % 1440 == 0) return '${m ~/ 1440} 天';
    if (m % 60 == 0) return '${m ~/ 60} 小时';
    return '$m 分钟';
  }

  static String _atText(String? atLocal) {
    if (atLocal == null || atLocal.isEmpty) return '指定时刻';
    final dt = DateTime.tryParse(atLocal);
    if (dt == null) return atLocal;
    return '${relativeDay(isoDate(dt.toLocal()))} ${clockTime(dt)}';
  }

  /// 后端给的 skipReason 是英文码（如 `task_not_scheduled`），
  /// 翻译成用户能理解的说法；认不出的原样显示，总比藏起来好。
  static String _skipReasonText(String raw) => switch (raw) {
        'task_not_scheduled' => '任务还没有排期',
        'no_planned_start' => '任务没有开始时间',
        'no_planned_end' => '任务没有截止时间',
        'disabled' => '规则已停用',
        'snoozed' => '已临时忽略',
        'task_completed' => '任务已完成',
        'task_canceled' => '任务已取消',
        'past' => '触发时间已过',
        _ => raw,
      };
}

/// 渠道的中文名。与通知中心保持一致。
String channelLabel(String wire) => switch (wire) {
      'inapp' || 'inbox' => '站内',
      'webpush' => '浏览器推送',
      'email' => '邮件',
      'dingtalk' => '钉钉',
      'feishu' => '飞书',
      'webhook' => 'Webhook',
      _ => '其他',
    };

/// 对话框返回的输入。
typedef _ReminderInput = ({
  TriggerKind kind,
  int? offsetMinutes,
  String? atLocal,
  List<String> channels,
  bool enabled,
});

class _ReminderDialog extends StatefulWidget {
  const _ReminderDialog({required this.existing});

  final Reminder? existing;

  static Future<_ReminderInput?> show(BuildContext context, {Reminder? existing}) {
    return showDialog<_ReminderInput>(
      context: context,
      builder: (_) => _ReminderDialog(existing: existing),
    );
  }

  @override
  State<_ReminderDialog> createState() => _ReminderDialogState();
}

class _ReminderDialogState extends State<_ReminderDialog> {
  late TriggerKind _kind;
  late TextEditingController _offset;
  late TextEditingController _atDate;
  late TextEditingController _atTime;
  late Set<String> _channels;
  late bool _enabled;

  /// 可选的渠道。站内一定有；其余取决于实例是否配置了对应渠道。
  ///
  /// 这里不查 `/channels` 再过滤：那条接口返回的是「配置了哪些外部渠道」，
  /// 而站内渠道永远可用。把没配置的也列出来，用户勾了会被服务端拒绝，
  /// 那种失败反而更让人困惑。所以只给站内 + 明确支持的几项。
  static const _channelOptions = ['inapp'];

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _kind = e?.triggerKind ?? TriggerKind.beforeStart;
    _offset = TextEditingController(text: '${e?.offsetMinutes ?? 30}');
    _enabled = e?.enabled ?? true;

    // at_time 时 atLocal 是 RFC3339 绝对时刻，拆成日期 + 时间两栏；
    // before_* 时是 HH:MM，只填时间。
    var date = todayIso();
    var time = '09:00';
    final raw = e?.atLocal;
    if (raw != null && raw.isNotEmpty) {
      final dt = DateTime.tryParse(raw);
      if (dt != null) {
        date = isoDate(dt.toLocal());
        time = clockTime(dt);
      } else if (RegExp(r'^\d{2}:\d{2}$').hasMatch(raw)) {
        time = raw;
      }
    }
    _atDate = TextEditingController(text: date);
    _atTime = TextEditingController(text: time);

    _channels = {...(e?.channels ?? const ['inapp'])};
    if (_channels.isEmpty) _channels = {'inapp'};
  }

  @override
  void dispose() {
    _offset.dispose();
    _atDate.dispose();
    _atTime.dispose();
    super.dispose();
  }

  void _submit() {
    if (_channels.isEmpty) return;

    if (_kind == TriggerKind.atTime) {
      final date = _atDate.text.trim();
      final time = _atTime.text.trim();
      if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date) ||
          !RegExp(r'^\d{2}:\d{2}$').hasMatch(time)) {
        return;
      }
      // at_time 要 RFC 3339 绝对时刻。这里按本地时区拼，
      // 因为用户填的就是他看到的钟点。
      final local = DateTime.tryParse('${date}T$time:00');
      if (local == null) return;
      Navigator.of(context).pop((
        kind: _kind,
        offsetMinutes: null,
        atLocal: local.toUtc().toIso8601String(),
        channels: _channels.toList(),
        enabled: _enabled,
      ));
      return;
    }

    final m = int.tryParse(_offset.text.trim());
    if (m == null || m < 0 || m > 527040) return;
    Navigator.of(context).pop((
      kind: _kind,
      offsetMinutes: m,
      atLocal: _atTime.text.trim(),
      channels: _channels.toList(),
      enabled: _enabled,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final isAtTime = _kind == TriggerKind.atTime;

    return AlertDialog(
      backgroundColor: c.surface,
      titlePadding: const EdgeInsets.fromLTRB(Space.x5, Space.x5, Space.x5, 0),
      contentPadding: const EdgeInsets.fromLTRB(Space.x5, Space.x3, Space.x5, 0),
      title: Text(
        widget.existing == null ? '添加提醒' : '修改提醒',
        style: Type.title(c).copyWith(fontSize: 17),
      ),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('触发方式', style: Type.tiny(c).copyWith(color: c.ink3)),
            const SizedBox(height: Space.x2),
            Wrap(
              spacing: Space.x2,
              runSpacing: Space.x2,
              children: [
                for (final k in TriggerKind.values)
                  _Chip(
                    label: k.label,
                    active: _kind == k,
                    onTap: () => setState(() => _kind = k),
                  ),
              ],
            ),
            const SizedBox(height: Space.x4),
            if (isAtTime) ...[
              Text('时刻', style: Type.tiny(c).copyWith(color: c.ink3)),
              const SizedBox(height: Space.x2),
              Row(
                children: [
                  Expanded(
                    child: _Field(controller: _atDate, hint: 'YYYY-MM-DD'),
                  ),
                  const SizedBox(width: Space.x3),
                  SizedBox(width: 88, child: _Field(controller: _atTime, hint: 'HH:MM')),
                ],
              ),
            ] else ...[
              Row(
                children: [
                  Text('提前', style: Type.tiny(c).copyWith(color: c.ink3)),
                  const SizedBox(width: Space.x3),
                  SizedBox(width: 88, child: _Field(controller: _offset, hint: '分钟')),
                  const SizedBox(width: Space.x3),
                  Text('分钟', style: Type.small(c).copyWith(color: c.ink3)),
                ],
              ),
              const SizedBox(height: Space.x3),
              Text('日期精度排期时的提醒时刻', style: Type.tiny(c).copyWith(color: c.ink3)),
              const SizedBox(height: Space.x2),
              SizedBox(width: 88, child: _Field(controller: _atTime, hint: 'HH:MM')),
            ],
            const SizedBox(height: Space.x4),
            Text('渠道', style: Type.tiny(c).copyWith(color: c.ink3)),
            const SizedBox(height: Space.x2),
            Wrap(
              spacing: Space.x2,
              children: [
                for (final ch in _channelOptions)
                  _Chip(
                    label: channelLabel(ch),
                    active: _channels.contains(ch),
                    onTap: () => setState(() {
                      if (!_channels.remove(ch)) _channels.add(ch);
                    }),
                  ),
              ],
            ),
            const SizedBox(height: Space.x3),
            GestureDetector(
              onTap: () => setState(() => _enabled = !_enabled),
              behavior: HitTestBehavior.opaque,
              child: Row(
                children: [
                  Icon(
                    _enabled ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                    size: 18,
                    color: _enabled ? c.ink : c.ink4,
                  ),
                  const SizedBox(width: Space.x2),
                  Text('启用', style: Type.small(c).copyWith(color: c.ink2)),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('取消', style: Type.small(c).copyWith(color: c.ink2)),
        ),
        TextButton(
          onPressed: _submit,
          child: Text('保存', style: Type.small(c).copyWith(color: c.ink)),
        ),
      ],
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({required this.controller, required this.hint});

  final TextEditingController controller;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return TextField(
      controller: controller,
      style: Type.body(c),
      decoration: InputDecoration(
        isDense: true,
        hintText: hint,
        hintStyle: Type.body(c).copyWith(color: c.ink4),
        border: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
        enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
        focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.ink)),
        contentPadding: const EdgeInsets.symmetric(vertical: Space.x1),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.active, required this.onTap});

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: Motion.hover,
        curve: Motion.settle,
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: Space.x3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.full),
          border: Border.all(color: active ? c.ink : c.line),
          color: active ? c.ink : Colors.transparent,
        ),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Text(label, style: Type.tiny(c).copyWith(color: active ? c.paper : c.ink3)),
        ),
      ),
    );
  }
}

class _MiniAction extends StatelessWidget {
  const _MiniAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.danger = false,
    this.accent = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool danger;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: 28,
          height: 28,
          child: Icon(
            icon,
            size: 15,
            color: danger ? c.danger : (accent ? c.ink2 : c.ink4),
          ),
        ),
      ),
    );
  }
}

class _LinkButton extends StatelessWidget {
  const _LinkButton({required this.label, required this.onTap, this.icon});

  final String label;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.x1, vertical: Space.x1),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 14, color: c.ink3),
              const SizedBox(width: 1),
            ],
            Text(label, style: Type.tiny(c).copyWith(color: c.ink2)),
          ],
        ),
      ),
    );
  }
}
