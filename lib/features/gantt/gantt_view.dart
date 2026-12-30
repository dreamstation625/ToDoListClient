import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/home_shell.dart';
import '../../app/revision_refresh.dart';
import '../../app/toast.dart';
import '../../data/api_client.dart';
import '../../data/datetime.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';
import '../tasks/task_detail.dart';

/// 甘特图。
///
/// 按文档第 2 节：宽屏可拖动改期，窄屏提供横向滚动并在详情里改期。
///
/// 这一版**先做只读 + 点击进详情改期**，拖动改期留待后续。理由：
/// 拖动要处理吸附粒度、跨天判定、版本冲突回滚、以及「拖到窗口外怎么办」，
/// 每一项都会引入难以在窄屏验证的边界。而「点开任务改排期」这个路径
/// 已经能完成同一件事，只是慢一点。先把可读的甘特做对，比做一个
/// 拖起来会丢数据的甘特更有价值。
///
/// 四组数据必须分开呈现（契约里语义完全不同）：
///   - bars：窗口内有排期的任务；
///   - unplanned：缺一端排期、画不成完整条；
///   - virtual：尚未物化的重复发生，**没有 id**，点它不能进详情；
///   - warnings：前置没做完后面就要开始。
class GanttView extends StatefulWidget {
  const GanttView({
    super.key,
    required this.state,
    required this.toast,
    required this.projectId,
  });

  final AppState state;
  final ToastCenter toast;
  final String projectId;

  @override
  State<GanttView> createState() => _GanttViewState();
}

class _GanttViewState extends State<GanttView> with RevisionRefresh<GanttView> {
  GanttWindow? _window;
  bool _loading = true;
  String? _error;

  @override
  AppState get appState => widget.state;

  /// 项目内任务的改动（新建、改期、完成）后静默重取甘特窗口。
  @override
  void onRevisionChanged() {
    _load(silent: true);
  }

  /// 窗口起点。默认今天往前 3 天，让人看到「已经开始但还没结束」的任务。
  late DateTime _from;

  static const _days = 30;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _from = DateTime(now.year, now.month, now.day - 3);
    _load();
  }

  String get _fromIso => isoDate(_from);
  String get _toIso => isoDate(DateTime(_from.year, _from.month, _from.day + _days));

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final w = await widget.state.cached<GanttWindow>(
        key: 'gantt:${widget.projectId}:$_fromIso:$_toIso',
        fetch: () async {
          final raw = await widget.state.api.ganttRaw(
            projectId: widget.projectId,
            from: _fromIso,
            to: _toIso,
            timeZone: widget.state.timeZone,
          );
          return (value: GanttWindow.fromJson(raw), snapshot: raw);
        },
        decode: (json) => GanttWindow.fromJson((json as Map).cast<String, dynamic>()),
      );
      if (!mounted) return;
      setState(() {
        _window = w;
        _loading = false;
        _error = null;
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

  void _shift(int days) {
    setState(() {
      _from = DateTime(_from.year, _from.month, _from.day + days);
    });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final width = MediaQuery.sizeOf(context).width;
    final pad = width >= 760 ? Space.x6 : Space.x4;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(pad, Space.x3, pad, Space.x2),
          child: Row(
            children: [
              Text('甘特', style: Type.title(c)),
              const SizedBox(width: Space.x3),
              Text(
                '${shortDateNumeric(_fromIso)} – ${shortDateNumeric(_toIso)}',
                style: Type.tiny(c).copyWith(color: c.ink4),
              ),
              const Spacer(),
              _NavButton(icon: Icons.chevron_left_rounded, onTap: () => _shift(-_days)),
              const SizedBox(width: Space.x1),
              _NavButton(icon: Icons.chevron_right_rounded, onTap: () => _shift(_days)),
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: c.line),
        Expanded(child: _body(c, pad)),
      ],
    );
  }

  Widget _body(AppColors c, double pad) {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 1.5),
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.x8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off_rounded, size: 26, color: c.ink4),
              const SizedBox(height: Space.x3),
              Text(_error!, textAlign: TextAlign.center,
                  style: Type.small(c).copyWith(color: c.ink3, height: 1.6)),
              const SizedBox(height: Space.x4),
              TextButton(
                onPressed: _load,
                child: Text('重试', style: Type.small(c).copyWith(color: c.ink)),
              ),
            ],
          ),
        ),
      );
    }

    final w = _window;
    if (w == null) return const SizedBox.shrink();

    final hasAny = w.bars.isNotEmpty || w.unplanned.isNotEmpty || w.virtual.isNotEmpty;
    if (!hasAny) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.view_timeline_outlined, size: 26, color: c.ink4),
            const SizedBox(height: Space.x3),
            Text('这个窗口里没有排期任务', style: Type.title(c).copyWith(fontSize: 17)),
            const SizedBox(height: Space.x2),
            Text('给任务加上开始与截止时间后会出现在这里',
                style: Type.tiny(c).copyWith(color: c.ink4)),
          ],
        ),
      );
    }

    final all = [...w.bars, ...w.virtual];
    final conflictIds = {
      for (final b in all)
        if (b.conflict) b.id,
    };

    return ListView(
      padding: EdgeInsets.fromLTRB(pad, Space.x3, pad, kBottomInset(context)),
      children: [
        if (w.warnings.isNotEmpty && w.warnEnabled)
          _WarningBlock(warnings: w.warnings),
        if (conflictIds.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.x3),
            child: Text(
              '${conflictIds.length} 条任务排期重叠',
              style: Type.tiny(c).copyWith(color: c.warn),
            ),
          ),
        if (all.isEmpty)
          // 全部任务都缺一端排期时，时间轴是空的。留白会让人以为加载失败，
          // 所以明确说清「为什么画不出来」以及「怎么才能画出来」。
          Container(
            padding: const EdgeInsets.symmetric(vertical: Space.x6),
            alignment: Alignment.center,
            child: Column(
              children: [
                Text(
                  '没有可画的条',
                  style: Type.small(c).copyWith(color: c.ink3),
                ),
                const SizedBox(height: Space.x1),
                Text(
                  '任务需要同时有开始与截止时间',
                  style: Type.tiny(c).copyWith(color: c.ink4),
                ),
              ],
            ),
          )
        else
          _Timeline(
            from: _from,
            days: _days,
            bars: all,
            onOpen: (bar) async {
              // 虚拟发生没有 id，点它不能进详情——它不是记录。
              if (bar.virtual || bar.id.isEmpty) return;
              // 详情里的改动会 bumpRevision，本页自动重取。
              await TaskDetailPage.show(context, widget.state, widget.toast, bar.id);
            },
          ),
        if (w.unplanned.isNotEmpty) ...[
          const SizedBox(height: Space.x6),
          Row(
            children: [
              Text('待排期', style: Type.label(c)),
              const SizedBox(width: Space.x2),
              Text('${w.unplanned.length}', style: Type.tiny(c).copyWith(color: c.ink4)),
            ],
          ),
          const SizedBox(height: Space.x2),
          for (final b in w.unplanned)
            _UnplannedRow(
              bar: b,
              onTap: () async {
                await TaskDetailPage.show(context, widget.state, widget.toast, b.id);
                if (mounted) await _load();
              },
            ),
        ],
      ],
    );
  }
}

/// 时间轴。
///
/// 布局方式：先按天算列宽（最小 22px），整条内容放进横向滚动。
/// 窄屏上 30 天放不下，必须横滚——文档也要求窄屏「提供横向滚动」。
class _Timeline extends StatelessWidget {
  const _Timeline({
    required this.from,
    required this.days,
    required this.bars,
    required this.onOpen,
  });

  final DateTime from;
  final int days;
  final List<GanttBar> bars;
  final ValueChanged<GanttBar> onOpen;

  static const _dayWidth = 24.0;
  static const _labelWidth = 132.0;
  static const _rowHeight = 30.0;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final totalWidth = days * _dayWidth;

    return SizedBox(
      height: 22 + bars.length * _rowHeight,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 左侧标题列固定，不参与横向滚动：滚动时还要能知道每行是谁。
          SizedBox(
            width: _labelWidth,
            child: Column(
              children: [
                const SizedBox(height: 22),
                for (final b in bars)
                  SizedBox(
                    height: _rowHeight,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        b.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Type.tiny(c).copyWith(
                          color: b.virtual ? c.ink4 : c.ink2,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: totalWidth,
                child: Stack(
                  children: [
                    // 日期表头 + 竖向网格线
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _GridPainter(
                          days: days,
                          from: from,
                          line: c.lineSoft,
                          today: c.accent.withValues(alpha: 0.28),
                        ),
                      ),
                    ),
                    // 表头日期数字
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      height: 22,
                      child: Row(
                        children: [
                          for (var i = 0; i < days; i++)
                            SizedBox(
                              width: _dayWidth,
                              child: _dayLabel(i),
                            ),
                        ],
                      ),
                    ),
                    // 任务条
                    for (var r = 0; r < bars.length; r++)
                      Positioned(
                        top: 22 + r * _rowHeight + 7,
                        left: 0,
                        right: 0,
                        height: _rowHeight - 14,
                        child: _Bar(
                          bar: bars[r],
                          from: from,
                          days: days,
                          dayWidth: _dayWidth,
                          onTap: () => onOpen(bars[r]),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _dayLabel(int i) {
    final d = DateTime(from.year, from.month, from.day + i);
    // 每 5 天标一次数字，其余留空：24px 一列放不下完整日期，
    // 全标出来会糊成一片。
    final show = i == 0 || d.day == 1 || i % 5 == 0;
    return Builder(
      builder: (context) {
        final c = AppTheme.of(context).colors;
        return Text(
          show ? '${d.day}' : '',
          textAlign: TextAlign.center,
          style: Type.tiny(c).copyWith(
            color: d.day == 1 ? c.ink3 : c.ink4,
            fontSize: 9,
          ),
        );
      },
    );
  }
}

/// 一条任务条。
class _Bar extends StatelessWidget {
  const _Bar({
    required this.bar,
    required this.from,
    required this.days,
    required this.dayWidth,
    required this.onTap,
  });

  final GanttBar bar;
  final DateTime from;
  final int days;
  final double dayWidth;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;

    // 起止按「天」定位。日期精度用 startDate/endDate（endDate 含当天，
    // 所以宽度要 +1 天）；分钟精度用 startAt/endAt 换算成本地日。
    final startDay = _dayIndex(bar.startDate, bar.startAt);
    final endDay = _dayIndex(bar.endDate, bar.endAt);
    if (startDay == null) return const SizedBox.shrink();

    // 缺一端时画成单日点，而不是整条——「画不成完整条」本身就是信息。
    final effectiveEnd = endDay ?? startDay;
    final left = (startDay * dayWidth).clamp(0.0, days * dayWidth);
    final rawWidth = (effectiveEnd - startDay + 1) * dayWidth;
    final width = rawWidth.clamp(dayWidth, days * dayWidth - left);

    if (left >= days * dayWidth) return const SizedBox.shrink();

    final color = bar.virtual
        ? c.ink4.withValues(alpha: 0.5)
        : bar.status == TaskStatus.completed
            ? c.ok.withValues(alpha: 0.75)
            : bar.conflict
                ? c.warn
                : c.ink.withValues(alpha: 0.78);

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: left,
          width: width,
          top: 0,
          bottom: 0,
          child: GestureDetector(
            onTap: onTap,
            child: MouseRegion(
              cursor: bar.virtual ? SystemMouseCursors.basic : SystemMouseCursors.click,
              child: Container(
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(Radii.sm),
                  // 虚拟发生用虚线感（低透明度 + 描边）表示「还不是记录」。
                  border: bar.virtual
                      ? Border.all(color: c.ink4, width: 1)
                      : null,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 把日期或时刻换算成窗口内的第几天。
  ///
  /// 日期精度直接用服务端给的本地日期，**不自己换算**——锚点是
  /// 「周三 00:00 Asia/Shanghai」，UTC 时刻是「周二 16:00Z」，
  /// 任何一处漏了时区都会把这一天显示成前一天。
  int? _dayIndex(String? dateStr, DateTime? at) {
    final iso = (dateStr != null && dateStr.isNotEmpty)
        ? dateStr
        : (at == null ? null : isoDate(at.toLocal()));
    if (iso == null) return null;
    final d = DateTime.tryParse(iso);
    if (d == null) return null;
    return DateTime(d.year, d.month, d.day).difference(from).inDays;
  }
}

/// 网格与表头分隔线。
class _GridPainter extends CustomPainter {
  _GridPainter({
    required this.days,
    required this.from,
    required this.line,
    required this.today,
  });

  final int days;
  final DateTime from;
  final Color line;
  final Color today;

  @override
  void paint(Canvas canvas, Size size) {
    final dayWidth = size.width / days;
    final thin = Paint()
      ..color = line
      ..strokeWidth = 1;

    // 每 5 天一条竖线，够定位又不至于把画面切碎。
    for (var i = 0; i <= days; i += 5) {
      final x = i * dayWidth;
      canvas.drawLine(Offset(x, 20), Offset(x, size.height), thin);
    }
    canvas.drawLine(const Offset(0, 20), Offset(size.width, 20), thin);

    // 今天的竖线用强调色，方便一眼找到「现在」。
    final todayIndex = DateTime.now().difference(
      DateTime(from.year, from.month, from.day),
    ).inDays;
    if (todayIndex >= 0 && todayIndex < days) {
      final p = Paint()
        ..color = today
        ..strokeWidth = 1.5;
      final x = todayIndex * dayWidth + dayWidth / 2;
      canvas.drawLine(Offset(x, 18), Offset(x, size.height), p);
    }
  }

  @override
  bool shouldRepaint(covariant _GridPainter old) =>
      old.days != days || old.from != from || old.line != line;
}

class _WarningBlock extends StatelessWidget {
  const _WarningBlock({required this.warnings});

  final List<({String predecessorId, String successorId, String reason, bool missing})> warnings;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Container(
      margin: const EdgeInsets.only(bottom: Space.x3),
      padding: const EdgeInsets.symmetric(horizontal: Space.x3, vertical: Space.x2),
      decoration: BoxDecoration(
        color: c.warnSoft,
        borderRadius: BorderRadius.circular(Radii.sm),
        border: Border.all(color: c.warn.withValues(alpha: 0.24)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final w in warnings)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Text(
                // missing 为真时是「两端有一端没排期，比较不了」，
                // 与「前置确实晚于后续」是两件事，措辞要分开。
                w.missing
                    ? '有一端没排期，无法比较先后'
                    : (w.reason.isNotEmpty ? w.reason : '前置的计划完成晚于后续的计划开始'),
                style: Type.tiny(c).copyWith(color: c.warn, height: 1.4),
              ),
            ),
        ],
      ),
    );
  }
}

class _UnplannedRow extends StatelessWidget {
  const _UnplannedRow({required this.bar, required this.onTap});

  final GanttBar bar;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.x2, horizontal: Space.x1),
        child: Row(
          children: [
            Icon(Icons.schedule_rounded, size: 13, color: c.ink4),
            const SizedBox(width: Space.x3),
            Expanded(
              child: Text(
                bar.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.small(c).copyWith(color: c.ink3),
              ),
            ),
            Text('缺一端排期', style: Type.tiny(c).copyWith(color: c.ink4)),
          ],
        ),
      ),
    );
  }
}

class _NavButton extends StatefulWidget {
  const _NavButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  State<_NavButton> createState() => _NavButtonState();
}

class _NavButtonState extends State<_NavButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Radii.sm),
            color: _hover ? c.paperSunk : Colors.transparent,
          ),
          child: Icon(widget.icon, size: 18, color: _hover ? c.ink : c.ink3),
        ),
      ),
    );
  }
}
