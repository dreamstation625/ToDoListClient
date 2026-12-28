import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/toast.dart';
import '../../data/api_client.dart';
import '../../data/datetime.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';

/// 工时登记区。
///
/// 挂在任务详情里，两种录入方式：
///
/// 1. **手工登记**：填日期、分钟、备注，直接提交。
/// 2. **计时**：开始计时，停止后**先让用户确认**日期与分钟，再提交。
///
/// 为什么计时不能自动提交：计时器的起点是「按下开始那一刻」，而人往往
/// 在意识到该计时之前已经开始干活了，或者忘了停。实测里最常见的修正是
/// 「少记了 20 分钟」。文档第 5 节也把「确认日期与分钟再提交」写成
/// 硬要求，所以这里停下来问一次。
///
/// 计时起点落盘，重进详情页或重启应用都能接着走。存的是**开始时刻**而非
/// 累计秒数：时刻是常量，`现在 - 开始时刻` 随时算都对，因此**不需要**任何
/// 后台任务或平台常驻能力——之前以为要后台任务，是把「计时」当成需要持续
/// 累加的状态，判断错了。
///
/// 超过 24 小时的遗留计时不恢复：忘了停的计时会变成「已计时 18 小时」，
/// 直接恢复等于默认那段时间都在干活，一点「停止」就提交一条荒唐工时。
class WorkLogSection extends StatefulWidget {
  const WorkLogSection({
    super.key,
    required this.state,
    required this.toast,
    required this.taskId,
  });

  final AppState state;
  final ToastCenter toast;
  final String taskId;

  @override
  State<WorkLogSection> createState() => _WorkLogSectionState();
}

class _WorkLogSectionState extends State<WorkLogSection> {
  List<WorkLog> _items = const [];
  int _totalMinutes = 0;
  bool _loading = true;
  String? _error;
  String? _busyId;

  /// 计时器。
  DateTime? _timerStart;
  Timer? _ticker;
  Duration _elapsed = Duration.zero;

  bool get _timerRunning => _timerStart != null;

  @override
  void initState() {
    super.initState();
    _load();
    // 与 _load 并行：恢复计时不该等工时列表回来。
    unawaited(_restoreTimer());
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.state.api.workLogs(widget.taskId);
      if (!mounted) return;
      setState(() {
        _items = res.items;
        _totalMinutes = res.totalMinutes;
        _loading = false;
      });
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

  /* --- 计时 --------------------------------------------------------- */

  void _startTimer() {
    final now = DateTime.now();
    setState(() {
      _timerStart = now;
      _elapsed = Duration.zero;
    });
    _persistTimer(now);
    _startTicker();
    widget.toast.success('已开始计时');
  }

  /// 把计时起点落盘。
  ///
  /// 失败不影响本次计时（内存里还在跑），只是重启后恢复不了。
  /// 不值得为此打断用户——大不了这次白计。
  void _persistTimer(DateTime start) {
    final scope = widget.state.cacheScope;
    if (scope == null) return;
    unawaited(
      widget.state.store
          .saveTimerStart(scope, widget.taskId, start)
          .catchError((Object e) => debugPrint('保存计时起点失败: $e')),
    );
  }

  void _startTicker() {
    _ticker?.cancel();
    // 一秒一跳足够：界面上只显示到分钟，秒位是为了让人确认「它在动」。
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      final start = _timerStart;
      if (!mounted || start == null) return;
      setState(() => _elapsed = DateTime.now().difference(start));
    });
  }

  /// 启动时恢复上次没停的计时。
  ///
  /// 判定交给 [restorableTimerElapsed]，那个函数有独立单测。
  Future<void> _restoreTimer() async {
    final scope = widget.state.cacheScope;
    if (scope == null) return;
    final start = await widget.state.store.readTimerStart(scope, widget.taskId);
    if (start == null || !mounted) return;

    final elapsed = restorableTimerElapsed(start, DateTime.now());
    if (elapsed == null) {
      await widget.state.store.clearTimerStart(scope, widget.taskId);
      if (!mounted) return;
      widget.toast.show('上次计时已超 24 小时，自动放弃');
      return;
    }
    setState(() {
      _timerStart = start;
      _elapsed = elapsed;
    });
    _startTicker();
  }

  Future<void> _stopTimer() async {
    final start = _timerStart;
    _ticker?.cancel();
    _ticker = null;
    if (start == null) return;

    final elapsed = DateTime.now().difference(start);
    setState(() {
      _timerStart = null;
      _elapsed = Duration.zero;
    });
    await _clearPersistedTimer();

    // 不足一分钟的计时没有登记价值，而且 minutes 下限是 1。
    final minutes = (elapsed.inSeconds / 60).round();
    if (minutes < 1) {
      widget.toast.show('不足一分钟，未记录');
      return;
    }
    await _confirmAndSubmit(
      initialMinutes: minutes,
      initialDate: isoDate(start),
      title: '计时结束',
      hint: '计时 ${_formatDuration(elapsed)}',
    );
  }

  Future<void> _cancelTimer() async {
    _ticker?.cancel();
    _ticker = null;
    setState(() {
      _timerStart = null;
      _elapsed = Duration.zero;
    });
    await _clearPersistedTimer();
    widget.toast.success('已放弃这次计时');
  }

  Future<void> _clearPersistedTimer() async {
    final scope = widget.state.cacheScope;
    if (scope == null) return;
    await widget.state.store.clearTimerStart(scope, widget.taskId);
  }

  /* --- 提交 --------------------------------------------------------- */

  /// 手工登记：先弹确认框，再提交。
  ///
  /// 两条路径（手工 / 计时）共用同一个确认框：日期和分钟是最容易出错的
  /// 两个字段，让它们在任何路径下都被看一眼，比只给计时加确认更一致。
  Future<void> _confirmAndSubmit({
    required int initialMinutes,
    required String initialDate,
    required String title,
    String? hint,
  }) async {
    final result = await showDialog<({String date, int minutes, String note})>(
      context: context,
      builder: (_) => _WorkLogDialog(
        title: title,
        hint: hint,
        initialDate: initialDate,
        initialMinutes: initialMinutes,
      ),
    );
    if (result == null) return;
    await _submit(date: result.date, minutes: result.minutes, note: result.note);
  }

  Future<void> _submit({
    required String date,
    required int minutes,
    String? note,
  }) async {
    try {
      await widget.state.api.addWorkLog(
        widget.taskId,
        date: date,
        minutes: minutes,
        note: note,
      );
      if (!mounted) return;
      widget.toast.success('已记 $minutes 分钟');
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    } catch (e) {
      if (!mounted) return;
      widget.toast.error(e.toString());
    }
  }

  Future<void> _delete(WorkLog log) async {
    setState(() => _busyId = log.id);
    try {
      await widget.state.api.deleteWorkLog(log.id, version: log.version);
      if (!mounted) return;
      widget.toast.success('已删除这笔工时');
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      // 409 说明这个版本已被别处改过。重新拉取让用户看到最新数字，
      // 而不是拿着一个过期的行继续操作。
      widget.toast.error(e.status == 409 ? '这笔工时已被修改，已刷新列表' : e.message);
      if (e.status == 409) await _load();
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  static String _formatDuration(Duration d) {
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    if (d.inHours > 0) return '${d.inHours} 小时 $m 分';
    return '$m 分 $s 秒';
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('工时', style: Type.label(c)),
            if (_totalMinutes > 0) ...[
              const SizedBox(width: Space.x2),
              Text(
                compactMinutes(_totalMinutes),
                style: Type.tiny(c).copyWith(color: c.ink3),
              ),
            ],
            const Spacer(),
            if (_timerRunning)
              Row(
                children: [
                  // 计时中每秒重建，用一个安静的小圆点代替数字跳动，
                  // 主要数字在下一行。
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: Space.x2),
                  Text(
                    _formatDuration(_elapsed),
                    style: Type.tiny(c).copyWith(
                      color: c.ink2,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: Space.x3),
                  _LinkButton(label: '停止', onTap: _stopTimer),
                  const SizedBox(width: Space.x2),
                  _LinkButton(label: '放弃', muted: true, onTap: _cancelTimer),
                ],
              )
            else
              Row(
                children: [
                  _LinkButton(
                    label: '计时',
                    icon: Icons.play_arrow_rounded,
                    onTap: _startTimer,
                  ),
                  const SizedBox(width: Space.x3),
                  _LinkButton(
                    label: '记一笔',
                    icon: Icons.add_rounded,
                    onTap: () => _confirmAndSubmit(
                      initialMinutes: 30,
                      initialDate: todayIso(),
                      title: '登记工时',
                    ),
                  ),
                ],
              ),
          ],
        ),
        if (_loading)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.x2),
            child: Text('读取工时…', style: Type.tiny(c).copyWith(color: c.ink4)),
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
            child: Text(
              '还没有登记工时。',
              style: Type.tiny(c).copyWith(color: c.ink4),
            ),
          )
        else
          for (final log in _items)
            _WorkLogRow(
              log: log,
              busy: _busyId == log.id,
              onDelete: () => _delete(log),
            ),
      ],
    );
  }
}

class _WorkLogRow extends StatefulWidget {
  const _WorkLogRow({required this.log, required this.busy, required this.onDelete});

  final WorkLog log;
  final bool busy;
  final VoidCallback onDelete;

  @override
  State<_WorkLogRow> createState() => _WorkLogRowState();
}

class _WorkLogRowState extends State<_WorkLogRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final log = widget.log;

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: Motion.hover,
        curve: Motion.settle,
        color: _hover ? c.paperSunk : Colors.transparent,
        padding: const EdgeInsets.symmetric(vertical: Space.x2, horizontal: Space.x1),
        child: Row(
          children: [
            // 时长用等宽数字并右对齐固定宽度：几笔叠在一起时，
            // 分钟数要能竖向对齐，否则一眼看不出谁多谁少。
            SizedBox(
              width: 56,
              child: Text(
                compactMinutes(log.minutes),
                textAlign: TextAlign.right,
                style: Type.small(c).copyWith(
                  color: c.ink2,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(width: Space.x3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    // logDate 已经是本地日历日，直接读，不做时区换算。
                    relativeDay(log.logDate),
                    style: Type.small(c).copyWith(color: c.ink2),
                  ),
                  if (log.note.isNotEmpty) ...[
                    const SizedBox(height: 1),
                    Text(
                      log.note,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Type.tiny(c).copyWith(color: c.ink4),
                    ),
                  ],
                ],
              ),
            ),
            if (widget.busy)
              const SizedBox(
                width: 11,
                height: 11,
                child: CircularProgressIndicator(strokeWidth: 1.4),
              )
            else
              AnimatedOpacity(
                opacity: _hover ? 1 : 0,
                duration: Motion.hover,
                child: GestureDetector(
                  onTap: widget.onDelete,
                  behavior: HitTestBehavior.opaque,
                  child: SizedBox(
                    width: 28,
                    height: 28,
                    child: Icon(Icons.close_rounded, size: 14, color: c.ink4),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 判断一个持久化的计时起点还能不能恢复；能则返回已计时长度。
///
/// 抽成顶层函数是为了能单测：这段判定藏在 widget 里就只能靠点界面验证，
/// 而它恰恰有三个容易写错的边界。
///
/// 返回 null 的情况：
/// - **已超过 24 小时**。忘了停的计时留到第二天，恢复出来就是「已计时 18
///   小时」，用户点一下停止就提交一条荒唐工时。宁可丢弃并告知。
/// - **起点在未来**。系统时钟被往回调过（或时区/设备时间被改），差值算出来
///   是负数，不能当成「还没开始」静默显示。
Duration? restorableTimerElapsed(DateTime start, DateTime now) {
  final spent = now.difference(start);
  if (spent.isNegative) return null;
  if (spent > const Duration(hours: 24)) return null;
  return spent;
}

/// 提交前的确认框。
///
/// 日期、分钟、备注三个字段，分钟用「小时 + 分钟」两栏输入——
/// 单栏「分钟」要求用户心算 90，而人记时间时想的是「一个半小时」。
/// 提交时再合成分钟，避开「把小时填进分钟」这个后端明确担心的错误。
class _WorkLogDialog extends StatefulWidget {
  const _WorkLogDialog({
    required this.title,
    required this.initialDate,
    required this.initialMinutes,
    this.hint,
  });

  final String title;
  final String? hint;
  final String initialDate;
  final int initialMinutes;

  @override
  State<_WorkLogDialog> createState() => _WorkLogDialogState();
}

class _WorkLogDialogState extends State<_WorkLogDialog> {
  late TextEditingController _date;
  late TextEditingController _hours;
  late TextEditingController _minutes;
  late TextEditingController _note;
  String? _error;

  @override
  void initState() {
    super.initState();
    _date = TextEditingController(text: widget.initialDate);
    _hours = TextEditingController(text: '${widget.initialMinutes ~/ 60}');
    _minutes = TextEditingController(text: '${widget.initialMinutes % 60}');
    _note = TextEditingController();
  }

  @override
  void dispose() {
    _date.dispose();
    _hours.dispose();
    _minutes.dispose();
    _note.dispose();
    super.dispose();
  }

  int get _total {
    final h = int.tryParse(_hours.text.trim()) ?? 0;
    final m = int.tryParse(_minutes.text.trim()) ?? 0;
    return h * 60 + m;
  }

  void _submit() {
    final date = _date.text.trim();
    // 只校验格式，不猜用户想填哪天。日期错会让工时落到错误的一天，
    // 而且事后很难发现。
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date)) {
      setState(() => _error = '日期格式应为 2026-11-28');
      return;
    }
    final total = _total;
    if (total < 1) {
      setState(() => _error = '至少 1 分钟');
      return;
    }
    // 后端上限 1440。这里先拦，避免提交后才报错丢掉输入。
    if (total > 1440) {
      setState(() => _error = '一天最多 1440 分钟');
      return;
    }
    Navigator.of(context).pop((date: date, minutes: total, note: _note.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;

    return AlertDialog(
      backgroundColor: c.surface,
      titlePadding: const EdgeInsets.fromLTRB(Space.x5, Space.x5, Space.x5, 0),
      contentPadding: const EdgeInsets.fromLTRB(Space.x5, Space.x3, Space.x5, 0),
      title: Text(widget.title, style: Type.title(c).copyWith(fontSize: 17)),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.hint != null) ...[
              Text(
                widget.hint!,
                style: Type.tiny(c).copyWith(color: c.ink3, height: 1.5),
              ),
              const SizedBox(height: Space.x3),
            ],
            _Field(
              label: '日期',
              controller: _date,
              hint: 'YYYY-MM-DD',
              keyboardType: TextInputType.datetime,
            ),
            const SizedBox(height: Space.x3),
            Text('时长', style: Type.tiny(c).copyWith(color: c.ink3)),
            const SizedBox(height: Space.x1),
            Row(
              children: [
                SizedBox(
                  width: 64,
                  child: _Field(
                    label: '',
                    controller: _hours,
                    hint: '时',
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setState(() => _error = null),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.x2),
                  child: Text('时', style: Type.small(c).copyWith(color: c.ink3)),
                ),
                SizedBox(
                  width: 64,
                  child: _Field(
                    label: '',
                    controller: _minutes,
                    hint: '分',
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setState(() => _error = null),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.x2),
                  child: Text('分', style: Type.small(c).copyWith(color: c.ink3)),
                ),
                const Spacer(),
                if (_total > 0)
                  Text(
                    '共 ${compactMinutes(_total)}',
                    style: Type.tiny(c).copyWith(color: c.ink4),
                  ),
              ],
            ),
            const SizedBox(height: Space.x3),
            _Field(
              label: '备注',
              controller: _note,
              hint: '做了什么，可选',
            ),
            if (_error != null) ...[
              const SizedBox(height: Space.x3),
              Text(_error!, style: Type.tiny(c).copyWith(color: c.danger)),
            ],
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
          child: Text('提交', style: Type.small(c).copyWith(color: c.ink)),
        ),
      ],
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({
    required this.label,
    required this.controller,
    required this.hint,
    this.keyboardType,
    this.onChanged,
  });

  final String label;
  final TextEditingController controller;
  final String hint;
  final TextInputType? keyboardType;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (label.isNotEmpty) ...[
          Text(label, style: Type.tiny(c).copyWith(color: c.ink3)),
          const SizedBox(height: 2),
        ],
        TextField(
          controller: controller,
          keyboardType: keyboardType,
          onChanged: onChanged,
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
        ),
      ],
    );
  }
}

class _LinkButton extends StatelessWidget {
  const _LinkButton({
    required this.label,
    required this.onTap,
    this.icon,
    this.muted = false,
  });

  final String label;
  final VoidCallback onTap;
  final IconData? icon;
  final bool muted;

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
              Icon(icon, size: 14, color: muted ? c.ink4 : c.ink3),
              const SizedBox(width: 1),
            ],
            Text(
              label,
              style: Type.tiny(c).copyWith(color: muted ? c.ink4 : c.ink2),
            ),
          ],
        ),
      ),
    );
  }
}
