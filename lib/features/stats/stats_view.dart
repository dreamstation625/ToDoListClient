import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/home_shell.dart';
import '../../app/refresh_feedback.dart';
import '../../app/revision_refresh.dart';
import '../../app/toast.dart';
import '../../data/datetime.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/refresh_button.dart';
import '../../design/tokens.dart';

/// 统计。
///
/// 三个原则，来自后端的统计口径说明：
///   1. 完成率的分母要减掉取消——主动放弃不该显示成效率下降；
///   2. 按时率的分母是「已完成且有截止快照」的，分母为零时显示「—」
///      而不是 0%；
///   3. 逾期要标出分母（有截止的任务数），否则「逾期 5 项」不知道除以什么。
///
/// 图表用手写 CustomPainter，不引图表库：这里只有一条双折线加面积，
/// 引库要多一份构建依赖与一套自己的主题系统，收益不成比例。
class StatsView extends StatefulWidget {
  const StatsView({super.key, required this.state, this.toast});

  final AppState state;

  /// 手动刷新后的结果提示。可空：单独挂载（测试或轻量场景）时只刷新不提示。
  final ToastCenter? toast;

  @override
  State<StatsView> createState() => _StatsViewState();
}

class _StatsViewState extends State<StatsView>
    with AutomaticKeepAliveClientMixin, RevisionRefresh<StatsView> {
  int _days = 30;
  StatsSummary? _summary;
  StatsTrend? _trend;
  StatsCompletion? _completion;
  /// 当前趋势的聚合粒度，用于图表标题说明。
  String _trendUnit = 'day';
  bool _loading = true;
  bool _refreshing = false;
  String? _error;
  int _loadSeq = 0;

  @override
  AppState get appState => widget.state;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 其他页面写入后静默重取统计。
  @override
  void onRevisionChanged() {
    _load(silent: true);
  }

  Future<String?> _load({bool silent = false}) async {
    final seq = ++_loadSeq;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final to = addDaysIso(todayIso(), 1);
    final from = addDaysIso(todayIso(), -(_days - 1));
    // 30 天以上按周聚合。
    //
    // 日桶在真实使用里绝大多数是 0（一个 30 天窗口里通常只有几天有活动），
    // 折线会退化成贴着底边的一条直线加一根孤立的针，看不出任何趋势。
    // 按周聚合后每桶都有 1~2 条，形状才有意义。
    final unit = _days >= 30 ? 'week' : 'day';
    try {
      final api = widget.state.api;
      final results = await Future.wait([
        api.statsSummary(from: from, to: to),
        api.statsTrend(from: from, to: to, unit: unit),
        api.statsCompletion(from: from, to: to),
      ]);
      if (!mounted || seq != _loadSeq) return null;
      setState(() {
        _summary = results[0] as StatsSummary;
        _trend = results[1] as StatsTrend;
        _completion = results[2] as StatsCompletion;
        _trendUnit = unit;
        _loading = false;
        _error = null;
      });
      return null;
    } catch (e) {
      if (!mounted || seq != _loadSeq) return null;
      final msg = e.toString();
      if (silent && _summary != null) {
        setState(() => _loading = false);
      } else {
        setState(() {
          _error = msg;
          _loading = false;
        });
      }
      return msg;
    }
  }

  /// 手动刷新按钮：转圈 + 结果提示。
  Future<void> _manualRefresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    final error = await _load(silent: true);
    if (!mounted) return;
    setState(() => _refreshing = false);
    final toast = widget.toast;
    if (toast != null) showRefreshResult(widget.state, toast, error);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final c = AppTheme.of(context).colors;
    final width = MediaQuery.sizeOf(context).width;
    final pad = width >= 1200 ? Space.x9 : (width >= 700 ? Space.x6 : Space.x4);

    return RefreshIndicator(
      onRefresh: () => _load(silent: true),
      color: c.ink,
      backgroundColor: c.surface,
      child: ListView(
        padding: EdgeInsets.fromLTRB(pad, Space.x8, pad, kBottomInset(context)),
        children: [
          Text('最近 $_days 天', style: Type.label(c)),
          const SizedBox(height: Space.x2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(child: Text('统计', style: Type.displayMedium(c))),
              RefreshButton(
                onPressed: _manualRefresh,
                busy: _refreshing,
                height: 32,
              ),
              const SizedBox(width: Space.x2),
              _RangePicker(
                value: _days,
                onChanged: (v) {
                  setState(() => _days = v);
                  _load();
                },
              ),
            ],
          ),
          const SizedBox(height: Space.x6),
          if (_error != null)
            Text(_error!, style: Type.body(c).copyWith(color: c.danger))
          else if (_loading)
            Text('载入中', style: Type.label(c))
          else ...[
            _figures(c),
            const SizedBox(height: Space.x8),
            _chart(c),
            if ((_completion?.projects.length ?? 0) > 0) ...[
              const SizedBox(height: Space.x8),
              _breakdown(c),
            ],
          ],
        ],
      ),
    );
  }

  /// 指标区：竖线分隔的数字栏，不用卡片。
  /// 数字本身承担视觉重量，边框只会把版面切碎。
  Widget _figures(AppColors c) {
    final s = _summary;
    if (s == null) return const SizedBox.shrink();

    final rate = s.onTimeRate;
    final items = <({String label, String value, String note, bool danger})>[
      (
        label: '完成',
        value: '${s.completed}',
        note: s.total > 0 ? '占 ${(s.completionRate * 100).round()}%' : '',
        danger: false,
      ),
      (label: '进行中', value: '${s.open}', note: '', danger: false),
      (
        label: '逾期',
        value: '${s.overdue}',
        note: s.withDue > 0 ? '有截止的 ${s.withDue} 条中' : '无截止任务',
        danger: s.overdue > 0,
      ),
      (
        label: '按时完成率',
        value: rate == null ? '—' : '${(rate * 100).round()}%',
        note: rate == null ? '暂无有截止的完成' : '${s.onTime} 按时 / ${s.late} 超时',
        danger: false,
      ),
      (
        label: '实际工时',
        value: formatMinutes(s.workMinutes),
        note: '',
        danger: false,
      ),
      (
        label: '预计工时',
        value: formatMinutes(s.estimateMinutes),
        note: s.workMinutes > 0 && s.estimateMinutes > 0
            ? '偏差 ${s.workMinutes >= s.estimateMinutes ? '+' : '−'}${formatMinutes((s.workMinutes - s.estimateMinutes).abs())}'
            : '',
        danger: false,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        // 手机上也要两列：六个指标排成一列要滚一整屏才看到图表，
        // 而这一页的主角是趋势图，指标只是前提。两列能把它们压进半屏。
        // 只在极窄（<340）时才退到单列，避免数字折行。
        final cols = constraints.maxWidth > 780 ? 3 : (constraints.maxWidth > 340 ? 2 : 1);
        return Container(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: c.ink4)),
          ),
          child: Wrap(
            children: [
              for (final it in items)
                SizedBox(
                  width: constraints.maxWidth / cols,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(0, Space.x4, Space.x4, Space.x4),
                    decoration: BoxDecoration(
                      border: Border(
                        right: BorderSide(color: c.line),
                        bottom: BorderSide(color: c.line),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(it.label, style: Type.label(c)),
                        const SizedBox(height: Space.x1),
                        Text(
                          it.value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Type.numeral(c).copyWith(
                            // 两列时每格只有约 160dp，「4 小时 50 分」这类
                            // 值在 26 号字下会超宽，收到 22 并允许省略。
                            fontSize: 22,
                            color: it.danger ? c.danger : c.ink,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(it.note, style: Type.tiny(c)),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _chart(AppColors c) {
    final buckets = _trend?.buckets ?? const <StatsBucket>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              _trendUnit == 'week' ? '新增与完成 · 每周' : '新增与完成 · 每日',
              style: Type.label(c),
            ),
            const Spacer(),
            _Legend(color: c.ink4, label: '新增'),
            const SizedBox(width: Space.x3),
            _Legend(color: c.accent, label: '完成'),
          ],
        ),
        const SizedBox(height: Space.x2),
        Container(height: 1, color: c.line),
        const SizedBox(height: Space.x4),
        if (buckets.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.x8),
            child: Center(child: Text('这个区间没有数据', style: Type.label(c))),
          )
        else ...[
          SizedBox(
            height: 180,
            width: double.infinity,
            child: CustomPaint(
              painter: _TrendPainter(
                buckets: buckets,
                createdColor: c.ink4,
                completedColor: c.accent,
                axisColor: c.line,
              ),
            ),
          ),
          const SizedBox(height: Space.x2),
          // x 轴只标首、中、尾三处。密了反而读不出来。
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final i in _tickIndices(buckets.length))
                Text(
                  shortDateNumeric(buckets[i].date),
                  style: Type.tiny(c).copyWith(color: c.ink4),
                ),
            ],
          ),
        ],
      ],
    );
  }

  List<int> _tickIndices(int n) {
    if (n <= 1) return [0];
    if (n == 2) return [0, 1];
    return [0, (n - 1) ~/ 2, n - 1];
  }

  Widget _breakdown(AppColors c) {
    final rows = _completion?.projects ?? const <ProjectBreakdown>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('按项目', style: Type.label(c)),
            const Spacer(),
            Text('完成率', style: Type.label(c)),
          ],
        ),
        const SizedBox(height: Space.x2),
        Container(height: 1, color: c.line),
        for (final p in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.x3),
            child: Row(
              children: [
                Expanded(
                  flex: 5,
                  child: Text(
                    p.projectName,
                    style: Type.small(c).copyWith(color: c.ink2),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Expanded(
                  flex: 4,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Space.x3),
                    child: Container(
                      height: 1,
                      color: c.line,
                      child: FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: p.rate.clamp(0.0, 1.0),
                        child: Container(height: 1, color: c.ink2),
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: 40,
                  child: Text(
                    '${(p.rate * 100).round()}%',
                    textAlign: TextAlign.right,
                    style: Type.tiny(c),
                  ),
                ),
                SizedBox(
                  width: 44,
                  child: Text(
                    '${p.completed}/${p.total - p.canceled}',
                    textAlign: TextAlign.right,
                    style: Type.tiny(c).copyWith(color: c.ink4),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _TrendPainter extends CustomPainter {
  _TrendPainter({
    required this.buckets,
    required this.createdColor,
    required this.completedColor,
    required this.axisColor,
  });

  final List<StatsBucket> buckets;
  final Color createdColor;
  final Color completedColor;
  final Color axisColor;

  @override
  void paint(Canvas canvas, Size size) {
    const padTop = 8.0;
    const padBottom = 6.0;
    final usable = size.height - padTop - padBottom;
    if (usable <= 0) return;

    final rawMax = buckets.fold<int>(
      0,
      (m, b) => math.max(m, math.max(b.created, b.completed)),
    );
    final maxY = math.max(1, rawMax);

    double xAt(int i) => buckets.length <= 1
        ? size.width / 2
        : (i / (buckets.length - 1)) * size.width;
    double yAt(int v) => padTop + usable - (v / maxY) * usable;

    void drawSeries(int Function(StatsBucket) pick, Color color, double fillAlpha) {
      final line = Path();
      for (var i = 0; i < buckets.length; i++) {
        final x = xAt(i);
        final y = yAt(pick(buckets[i]));
        if (i == 0) {
          line.moveTo(x, y);
        } else {
          line.lineTo(x, y);
        }
      }

      if (fillAlpha > 0) {
        final area = Path.from(line)
          ..lineTo(xAt(buckets.length - 1), size.height)
          ..lineTo(xAt(0), size.height)
          ..close();
        canvas.drawPath(area, Paint()..color = color.withValues(alpha: fillAlpha));
      }

      canvas.drawPath(
        line,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round
          ..isAntiAlias = true,
      );
    }

    // 先画新增（次要信息、更淡），再画完成（主要信息、压在上面）。
    drawSeries((b) => b.created, createdColor, 0.06);
    drawSeries((b) => b.completed, completedColor, 0.09);

    // 桶很少时（按周聚合通常只有 4~5 个）补上数据点。
    // 只有折线的话，一个孤立的高值看起来像一根针，读者无法确认
    // 「这里确实有一个数」还是「画错了」。
    if (buckets.length <= 8) {
      void drawDots(int Function(StatsBucket) pick, Color color) {
        for (var i = 0; i < buckets.length; i++) {
          final v = pick(buckets[i]);
          if (v == 0) continue;
          canvas.drawCircle(
            Offset(xAt(i), yAt(v)),
            2.2,
            Paint()..color = color,
          );
        }
      }

      drawDots((b) => b.created, createdColor);
      drawDots((b) => b.completed, completedColor);
    }

    // 底轴
    canvas.drawLine(
      Offset(0, size.height - 0.5),
      Offset(size.width, size.height - 0.5),
      Paint()
        ..color = axisColor
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(covariant _TrendPainter old) =>
      old.buckets != buckets ||
      old.createdColor != createdColor ||
      old.completedColor != completedColor;
}

class _Legend extends StatelessWidget {
  const _Legend({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 12, height: 2, color: color),
        const SizedBox(width: 5),
        Text(label, style: Type.tiny(c)),
      ],
    );
  }
}

class _RangePicker extends StatelessWidget {
  const _RangePicker({required this.value, required this.onChanged});

  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(Radii.sm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final d in const [7, 30, 90])
            GestureDetector(
              onTap: () => onChanged(d),
              child: AnimatedContainer(
                duration: Motion.hover,
                curve: Motion.settle,
                height: 30,
                padding: const EdgeInsets.symmetric(horizontal: Space.x3),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: value == d ? c.ink : Colors.transparent,
                  borderRadius: BorderRadius.circular(Radii.sm - 1),
                ),
                child: Text(
                  '$d 天',
                  style: Type.tiny(c).copyWith(color: value == d ? c.paper : c.ink3),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
