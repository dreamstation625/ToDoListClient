import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/toast.dart';
import '../../data/api_client.dart';
import '../../data/datetime.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';

/// 任务详情里的重复区。
///
/// 一条任务最多挂一个系列（服务端也没禁止多个，但界面按「有没有」处理——
/// 两个重复规则同时作用于一条任务在语义上就说不通）。
///
/// 三个关键点：
///
/// 1. **预览必须用服务端算。** 客户端自己推「每月最后一个工作日」
///    几乎必然出错，而且错法各不相同（月末、节假日、闰年）。
///    `/recurrence-series/preview` 就是给界面画预览用的。
/// 2. **`completionBased` 要单独提示。** 完成后重复没有未来，
///    `occurrences` 必然是空的。只显示空时间轴会被误读成「没有安排」。
/// 3. **改期不改 occurrenceKey。** 每次发生的标识一经生成就不再变化，
///    这是「改期记例外而不是重新生成」的基础。界面不去碰它。
class RecurrenceSection extends StatefulWidget {
  const RecurrenceSection({
    super.key,
    required this.state,
    required this.toast,
    required this.taskId,
    required this.projectId,
    required this.anchorDate,
  });

  final AppState state;
  final ToastCenter toast;
  final String taskId;
  final String projectId;

  /// 起点。默认用任务的排期日期，没有排期就用今天。
  final String anchorDate;

  @override
  State<RecurrenceSection> createState() => _RecurrenceSectionState();
}

class _RecurrenceSectionState extends State<RecurrenceSection> {
  RecurrenceSeries? _series;
  List<RecurrenceOccurrence> _upcoming = const [];
  bool _completionBased = false;
  bool _loading = true;
  String? _error;
  bool _busy = false;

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
      final list = await widget.state.api.recurrenceSeries(
        resourceType: 'task',
        resourceId: widget.taskId,
      );
      if (!mounted) return;
      final s = list.isEmpty ? null : list.first;
      setState(() {
        _series = s;
        _loading = false;
      });
      if (s != null) await _loadUpcoming(s);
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

  Future<void> _loadUpcoming(RecurrenceSeries s) async {
    try {
      // 从今天往后看 3 个月。窗口太短看不出「每月最后一个工作日」这类
      // 规则的形状，太长则一次拉几百条没人看。
      final res = await widget.state.api.previewRecurrence(
        rule: s.rule.raw,
        anchorAt: s.anchorAt,
        timeZone: s.timeZone,
        // 从库里读出的系列必须显式传 allDay（anchorAt 一律是 RFC3339，
        // 靠格式推断会把日期精度判成分钟精度）。
        allDay: s.anchorAt.length <= 10,
        from: todayIso(),
        to: _addDays(todayIso(), 90),
        limit: 8,
      );
      if (!mounted) return;
      setState(() {
        _upcoming = res.occurrences;
        _completionBased = res.completionBased;
      });
    } catch (_) {
      // 预览失败不影响看到规则本身。
    }
  }

  static String _addDays(String iso, int days) {
    final d = DateTime.tryParse(iso) ?? DateTime.now();
    return isoDate(DateTime(d.year, d.month, d.day + days));
  }

  Future<void> _create() async {
    final rule = await _RuleDialog.show(context, initial: null);
    if (rule == null) return;
    setState(() => _busy = true);
    try {
      await widget.state.api.createRecurrence(
        taskId: widget.taskId,
        rule: rule,
        anchorAt: widget.anchorDate,
        timeZone: widget.state.timeZone,
        projectId: widget.projectId,
        // 起点是日期字符串就是日期精度。让服务端按格式推断也行，
        // 但显式传更稳：将来 anchorAt 换成带时刻的也不会静默改变精度。
        allDay: widget.anchorDate.length <= 10,
      );
      if (!mounted) return;
      widget.toast.success('已设置重复');
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _togglePause() async {
    final s = _series;
    if (s == null) return;
    setState(() => _busy = true);
    try {
      final next = s.paused
          ? await widget.state.api.resumeRecurrence(s.id)
          : await widget.state.api.pauseRecurrence(s.id);
      if (!mounted) return;
      setState(() => _series = next);
      widget.toast.success(next.paused ? '已暂停' : '已恢复');
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final s = _series;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('重复', style: Type.label(c)),
            const Spacer(),
            if (_busy)
              const SizedBox(
                width: 11,
                height: 11,
                child: CircularProgressIndicator(strokeWidth: 1.4),
              )
            else if (s == null)
              _LinkButton(label: '设置', icon: Icons.repeat_rounded, onTap: _create)
            else
              // 只有「暂停 / 恢复」：服务端没有删除系列的端点
              // （DELETE 返回 405），所以不做「取消」按钮——
              // 点了必然失败的按钮比没有按钮更糟。
              _LinkButton(
                label: s.paused ? '恢复' : '暂停',
                onTap: _togglePause,
              ),
          ],
        ),
        if (_loading)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.x2),
            child: Text('读取重复规则…', style: Type.tiny(c).copyWith(color: c.ink4)),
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
        else if (s == null)
          Padding(
            padding: const EdgeInsets.only(top: Space.x2),
            child: Text('不重复。', style: Type.tiny(c).copyWith(color: c.ink4)),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.only(top: Space.x2),
            child: Row(
              children: [
                Text(
                  s.rule.describe(),
                  style: Type.small(c).copyWith(
                    color: s.paused ? c.ink3 : c.ink2,
                  ),
                ),
                if (s.paused) ...[
                  const SizedBox(width: Space.x2),
                  Text('已暂停', style: Type.tiny(c).copyWith(color: c.warn)),
                ],
              ],
            ),
          ),
          if (s.untilAt != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '到 ${shortDate(isoDate(s.untilAt!))} 为止',
                style: Type.tiny(c).copyWith(color: c.ink4),
              ),
            ),
          // 预览。完成后重复没有未来，必须说清而不是画空列表。
          if (_completionBased)
            Padding(
              padding: const EdgeInsets.only(top: Space.x2),
              child: Text(
                '完成后自动生成下一次',
                style: Type.tiny(c).copyWith(color: c.ink4),
              ),
            )
          else if (_upcoming.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: Space.x2),
              child: Wrap(
                spacing: Space.x2,
                runSpacing: Space.x1,
                children: [
                  for (final o in _upcoming)
                    Text(
                      // plannedDate 由服务端算好，直接用，不再做时区换算。
                      relativeDay(o.plannedDate),
                      style: Type.tiny(c).copyWith(color: c.ink4),
                    ),
                ],
              ),
            ),
        ],
      ],
    );
  }
}

/// 规则编辑器。
///
/// 只暴露常用字段（interval / weekdays / dayOfMonth / month / until），
/// 因为界面上填不出「未知字段」——服务端会拒绝未知字段，而这里本来就
/// 只发已知的。
class _RuleDialog extends StatefulWidget {
  const _RuleDialog({required this.initial});

  final Map<String, dynamic>? initial;

  static Future<Map<String, dynamic>?> show(
    BuildContext context, {
    Map<String, dynamic>? initial,
  }) {
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _RuleDialog(initial: initial),
    );
  }

  @override
  State<_RuleDialog> createState() => _RuleDialogState();
}

class _RuleDialogState extends State<_RuleDialog> {
  late RecurrenceKind _kind;
  late TextEditingController _interval;
  late TextEditingController _dayOfMonth;
  late TextEditingController _month;
  late Set<int> _weekdays;

  @override
  void initState() {
    super.initState();
    final raw = widget.initial;
    final rule = RecurrenceRule.fromJson(raw);
    _kind = raw == null ? RecurrenceKind.weekly : rule.kind;
    _interval = TextEditingController(text: '${rule.interval}');
    _dayOfMonth = TextEditingController(text: '${rule.dayOfMonth ?? 1}');
    _month = TextEditingController(text: '${rule.month ?? 1}');
    _weekdays = rule.weekdays.isEmpty ? {DateTime.now().weekday} : {...rule.weekdays};
  }

  @override
  void dispose() {
    _interval.dispose();
    _dayOfMonth.dispose();
    _month.dispose();
    super.dispose();
  }

  void _submit() {
    final n = int.tryParse(_interval.text.trim()) ?? 1;
    final rule = <String, dynamic>{'kind': _kind.wire};
    if (_kind != RecurrenceKind.monthlyLastWeekday) {
      if (n > 1 || _kind != RecurrenceKind.afterCompletion) rule['interval'] = n;
    }
    switch (_kind) {
      case RecurrenceKind.weekly:
        if (_weekdays.isEmpty) return;
        // weekly 必须给 weekdays：{kind: weekly} 推不出「一周里的哪几天」，
        // 服务端会拒绝而不是猜一个缺省值。
        rule['weekdays'] = (_weekdays.toList()..sort());
      case RecurrenceKind.monthly:
        rule['dayOfMonth'] = int.tryParse(_dayOfMonth.text.trim()) ?? 1;
      case RecurrenceKind.yearly:
        rule['month'] = int.tryParse(_month.text.trim()) ?? 1;
        rule['dayOfMonth'] = int.tryParse(_dayOfMonth.text.trim()) ?? 1;
      case RecurrenceKind.afterCompletion:
        rule['unit'] = 'day';
      case RecurrenceKind.daily:
      case RecurrenceKind.monthlyLastWeekday:
        break;
    }
    Navigator.of(context).pop(rule);
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;

    return AlertDialog(
      backgroundColor: c.surface,
      titlePadding: const EdgeInsets.fromLTRB(Space.x5, Space.x5, Space.x5, 0),
      contentPadding: const EdgeInsets.fromLTRB(Space.x5, Space.x3, Space.x5, 0),
      title: Text('重复规则', style: Type.title(c).copyWith(fontSize: 17)),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: Space.x2,
              runSpacing: Space.x2,
              children: [
                for (final k in RecurrenceKind.values)
                  _Chip(
                    label: k.label,
                    active: _kind == k,
                    onTap: () => setState(() => _kind = k),
                  ),
              ],
            ),
            const SizedBox(height: Space.x4),
            if (_kind == RecurrenceKind.weekly) ...[
              Text('星期', style: Type.tiny(c).copyWith(color: c.ink3)),
              const SizedBox(height: Space.x2),
              Wrap(
                spacing: Space.x1,
                children: [
                  for (var d = 1; d <= 7; d++)
                    _Chip(
                      label: _weekNames[d - 1],
                      active: _weekdays.contains(d),
                      onTap: () => setState(() {
                        if (!_weekdays.remove(d)) _weekdays.add(d);
                      }),
                    ),
                ],
              ),
              const SizedBox(height: Space.x3),
            ],
            if (_kind == RecurrenceKind.monthly || _kind == RecurrenceKind.yearly) ...[
              Row(
                children: [
                  if (_kind == RecurrenceKind.yearly) ...[
                    Text('月', style: Type.tiny(c).copyWith(color: c.ink3)),
                    const SizedBox(width: Space.x2),
                    SizedBox(width: 64, child: _Field(controller: _month, hint: '1-12')),
                    const SizedBox(width: Space.x4),
                  ],
                  Text('日', style: Type.tiny(c).copyWith(color: c.ink3)),
                  const SizedBox(width: Space.x2),
                  SizedBox(width: 64, child: _Field(controller: _dayOfMonth, hint: '1-31')),
                ],
              ),
              const SizedBox(height: Space.x3),
            ],
            if (_kind == RecurrenceKind.daily ||
                _kind == RecurrenceKind.weekly ||
                _kind == RecurrenceKind.monthly) ...[
              Row(
                children: [
                  Text('间隔', style: Type.tiny(c).copyWith(color: c.ink3)),
                  const SizedBox(width: Space.x2),
                  SizedBox(width: 64, child: _Field(controller: _interval, hint: '1')),
                ],
              ),
            ],
            if (_kind == RecurrenceKind.monthlyLastWeekday)
              Text(
                '每月最后一个周一至周五',
                style: Type.tiny(c).copyWith(color: c.ink4),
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

  static const _weekNames = ['一', '二', '三', '四', '五', '六', '日'];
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
      keyboardType: TextInputType.number,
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
