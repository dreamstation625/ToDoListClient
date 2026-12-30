import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/home_shell.dart';
import '../../app/refresh_feedback.dart';
import '../../app/revision_refresh.dart';
import '../../app/toast.dart';
import '../../data/api_client.dart';
import '../../data/datetime.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/refresh_button.dart';
import '../../design/tokens.dart';
import '../tasks/task_detail.dart';

/// 日历。
///
/// 月视图固定 6 行 42 格：高度恒定，切月份时版面不跳。
/// 条目落格一律用服务端给的 `startDateLocal`，不自己换算时刻——
/// 「周三 00:00 东八区」的 UTC 是「周二 16:00Z」，漏一次时区就整体偏一天。
class CalendarView extends StatefulWidget {
  const CalendarView({super.key, required this.state, required this.toast});

  final AppState state;
  final ToastCenter toast;

  @override
  State<CalendarView> createState() => _CalendarViewState();
}

class _CalendarViewState extends State<CalendarView>
    with AutomaticKeepAliveClientMixin, RevisionRefresh<CalendarView> {
  /// 是否周视图。初始值在首帧按宽度决定，见 [_decided]。
  bool _week = false;
  bool _decided = false;

  /// 第一次拿到约束后决定视图形态。
  ///
  /// 手机宽度下月视图每格只有约 50dp，任务标题会被截成两个字（「评…」），
  /// 一条读不出内容的任务等于没显示。所以窄屏默认周视图——
  /// 每天一整行，标题能读全。用户仍可手动切回月视图。
  void _decideOnce(double width) {
    if (_decided) return;
    _decided = true;
    _week = width < 700;
  }

  late String _cursor = todayIso();
  CalendarWindow? _window;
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
    _cursor = _week ? todayIso() : startOfMonthIso(todayIso());
  }

  /// 其他页面写入后静默重取当前窗口。
  @override
  void onRevisionChanged() {
    _load(silent: true);
  }

  ({String from, String to}) get _range {
    if (_week) {
      final from = startOfWeekIso(_cursor);
      return (from: from, to: addDaysIso(from, 7));
    }
    final first = startOfMonthIso(_cursor);
    final from = startOfWeekIso(first);
    return (from: from, to: addDaysIso(from, 42));
  }

  Future<String?> _load({bool silent = false}) async {
    final seq = ++_loadSeq;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      // 缓存键带上窗口起止：不同周的视图是不同的数据，
      // 用同一个键会让翻到上周时看到本周的缓存。
      final w = await widget.state.cached<CalendarWindow>(
        key: 'calendar:${_range.from}:${_range.to}',
        fetch: () async {
          final raw = await widget.state.api.calendarRaw(
            from: _range.from,
            to: _range.to,
            timeZone: widget.state.timeZone,
          );
          return (value: CalendarWindow.fromJson(raw), snapshot: raw);
        },
        decode: (json) =>
            CalendarWindow.fromJson((json as Map).cast<String, dynamic>()),
      );
      if (!mounted || seq != _loadSeq) return null;
      setState(() {
        _window = w;
        _loading = false;
        _error = null;
      });
      return null;
    } catch (e) {
      if (!mounted || seq != _loadSeq) return null;
      final msg = (e is ApiException && e.isNetwork)
          ? '连不上服务，日历还没有缓存。'
          : e.toString();
      if (silent && _window != null) {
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
    showRefreshResult(widget.state, widget.toast, error);
  }

  void _step(int delta) {
    setState(() {
      _cursor = _week ? addDaysIso(_cursor, delta * 7) : addMonthsIso(_cursor, delta);
    });
    _load();
  }

  void _goToday() {
    setState(() {
      _cursor = _week ? todayIso() : startOfMonthIso(todayIso());
    });
    _load();
  }

  String get _headerLabel {
    if (_week) {
      final from = startOfWeekIso(_cursor);
      final to = addDaysIso(from, 6);
      return '${shortDateNumeric(from)} — ${shortDateNumeric(to)}';
    }
    return monthTitle(_cursor);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final c = AppTheme.of(context).colors;
    final width = MediaQuery.sizeOf(context).width;

    if (!_decided) {
      _decideOnce(width);
      // 首帧才定下来，所以这里补一次加载，避免先按月视图取一遍再重取。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _cursor = _week ? todayIso() : startOfMonthIso(todayIso());
        });
        _load();
      });
    }
    final pad = width >= 1200 ? Space.x9 : (width >= 700 ? Space.x6 : Space.x4);

    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(pad, Space.x8, pad, 0),
          sliver: SliverToBoxAdapter(child: _header(c)),
        ),
        if (_error != null)
          SliverPadding(
            padding: EdgeInsets.all(pad),
            sliver: SliverToBoxAdapter(
              child: Text(_error!, style: Type.body(c).copyWith(color: c.danger)),
            ),
          )
        else if (_loading)
          SliverPadding(
            padding: EdgeInsets.all(pad),
            sliver: SliverToBoxAdapter(child: Text('载入中', style: Type.label(c))),
          )
        else
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad, Space.x5, pad, 0),
            sliver: SliverToBoxAdapter(child: _grid(c, width)),
          ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(pad, Space.x3, pad, kBottomInset(context)),
          sliver: SliverToBoxAdapter(
            child: _window?.truncated == true
                ? Text(
                    '窗口内条目超出查询上限，当前只显示了一部分。',
                    style: Type.tiny(c).copyWith(color: c.warn),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }

  Widget _header(AppColors c) {
    final compact = MediaQuery.sizeOf(context).width < 620;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_week ? '周视图' : '月视图', style: Type.label(c)),
        const SizedBox(height: Space.x2),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Text(
                _headerLabel,
                style: compact ? Type.displaySmall(c) : Type.displayMedium(c),
              ),
            ),
            RefreshButton(
              onPressed: _manualRefresh,
              busy: _refreshing,
              height: 32,
            ),
            const SizedBox(width: Space.x2),
            _Segmented(
              options: const [('月', false), ('周', true)],
              value: _week,
              onChanged: (v) {
                setState(() => _week = v);
                _load();
              },
            ),
          ],
        ),
        const SizedBox(height: Space.x4),
        Row(
          children: [
            _StepButton(icon: Icons.chevron_left_rounded, onTap: () => _step(-1)),
            TextButton(
              onPressed: _goToday,
              style: TextButton.styleFrom(minimumSize: const Size(56, 32)),
              child: Text('今天', style: Type.small(c)),
            ),
            _StepButton(icon: Icons.chevron_right_rounded, onTap: () => _step(1)),
          ],
        ),
      ],
    );
  }

  Widget _grid(AppColors c, double width) {
    final byDate = _window?.groupByDate() ?? const {};
    final start = _range.from;
    final count = _week ? 7 : 42;
    final cellHeight = _week ? (width < 700 ? 240.0 : 420.0) : (width < 700 ? 84.0 : 116.0);

    // 窄屏的周视图不走网格。
    //
    // 7 列在手机上是每列 ~48dp，标题只能显示两个字（「评…」），
    // 而一条读不出内容的任务等于没显示。改成按天分组的纵向列表：
    // 每天一行日期 + 该天的全部条目，标题能读全，也符合手机
    // 「上下滑动看时间线」的习惯。宽屏才用真正的 7 列网格。
    if (_week && width < 700) {
      return _weekList(c, start, byDate);
    }

    return Column(
      children: [
        Row(
          children: [
            for (final w in const ['一', '二', '三', '四', '五', '六', '日'])
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: Space.x2),
                  child: Text(w, style: Type.label(c)),
                ),
              ),
          ],
        ),
        // 网格用 1px 间隙 + 底色做分隔线，比给每格加边框更均匀，
        // 不会出现相邻两格边框叠成两像素。
        Container(
          decoration: BoxDecoration(
            color: c.line,
            border: Border.all(color: c.line),
            borderRadius: BorderRadius.circular(Radii.sm),
          ),
          child: Column(
            children: [
              for (var row = 0; row < count ~/ 7; row++)
                Row(
                  children: [
                    for (var col = 0; col < 7; col++)
                      Expanded(
                        child: _Cell(
                          date: addDaysIso(start, row * 7 + col),
                          entries: byDate[addDaysIso(start, row * 7 + col)] ?? const [],
                          inMonth: _week || addDaysIso(start, row * 7 + col).substring(0, 7) == _cursor.substring(0, 7),
                          height: cellHeight,
                          colors: c,
                          maxRows: _week ? 20 : 3,
                          onOpen: (entry) async {
                            if (entry.id != null && !entry.isEvent) {
                              // 详情里的保存、完成、删除会 bumpRevision，
                              // 本页通过 RevisionRefresh 自动重取当前窗口。
                              await TaskDetailPage.show(
                                context,
                                widget.state,
                                widget.toast,
                                entry.id!,
                              );
                            }
                          },
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Cell extends StatefulWidget {
  const _Cell({
    required this.date,
    required this.entries,
    required this.inMonth,
    required this.height,
    required this.colors,
    required this.maxRows,
    required this.onOpen,
  });

  final String date;
  final List<CalendarEntry> entries;
  final bool inMonth;
  final double height;
  final AppColors colors;
  final int maxRows;
  final ValueChanged<CalendarEntry> onOpen;

  @override
  State<_Cell> createState() => _CellState();
}

class _CellState extends State<_Cell> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final isToday = widget.date == todayIso();
    final day = parseIsoDate(widget.date).day;

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: Motion.hover,
        curve: Motion.settle,
        height: widget.height,
        padding: const EdgeInsets.fromLTRB(Space.x2, Space.x1 + 2, Space.x2, Space.x2),
        decoration: BoxDecoration(
          color: !widget.inMonth
              ? c.paperSunk
              : _hover
                  ? c.surface
                  : c.paper,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '$day',
                  style: Type.tiny(c).copyWith(
                    color: isToday
                        ? c.accent
                        : widget.inMonth
                            ? c.ink2
                            : c.ink4,
                    fontWeight: isToday ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
                if (isToday) ...[
                  const SizedBox(width: 3),
                  Text('今天', style: Type.tiny(c).copyWith(color: c.accent, fontSize: 9)),
                ],
              ],
            ),
            const SizedBox(height: 2),
            Expanded(
              child: ClipRect(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final e in widget.entries.take(widget.maxRows))
                      _EntryChip(entry: e, colors: c, onTap: () => widget.onOpen(e)),
                    if (widget.entries.length > widget.maxRows)
                      Padding(
                        padding: const EdgeInsets.only(top: 1, left: 3),
                        child: Text(
                          '+${widget.entries.length - widget.maxRows}',
                          style: Type.tiny(c).copyWith(color: c.ink4, fontSize: 10),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EntryChip extends StatelessWidget {
  const _EntryChip({required this.entry, required this.colors, required this.onTap});

  final CalendarEntry entry;
  final AppColors colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    // 左侧一道 2px 色条区分类型。不用整行填色——六行里全是色块
    // 会让日历变成调色盘，反而看不出哪条是任务。
    final color = entry.isEvent
        ? c.focus
        : entry.status == TaskStatus.completed
            ? c.ok
            : entry.status == TaskStatus.canceled
                ? c.lineStrong
                : c.ink4;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 1),
        padding: const EdgeInsets.only(left: 4, top: 1, bottom: 1, right: 2),
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(
              // 虚拟重复实例降低不透明度：它是排期预览，不是已存在的事实。
              // Flutter 的 BorderSide 只有 none/solid 两种样式，做不到虚线，
              // 所以用透明度区分而不是硬造一个自绘边框——这个差别足够被看见，
              // 又不至于让条目在密集的月视图里消失。
              color: entry.virtual ? color.withValues(alpha: 0.45) : color,
              width: 2,
            ),
          ),
        ),
        child: Text(
          entry.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Type.tiny(c).copyWith(
            fontSize: 10.5,
            color: entry.status == TaskStatus.completed || entry.status == TaskStatus.canceled
                ? c.ink3
                : c.ink2,
            decoration: entry.status == TaskStatus.completed || entry.status == TaskStatus.canceled
                ? TextDecoration.lineThrough
                : null,
            decorationColor: c.ink4,
          ),
        ),
      ),
    );
  }
}

class _Segmented extends StatelessWidget {
  const _Segmented({required this.options, required this.value, required this.onChanged});

  final List<(String, bool)> options;
  final bool value;
  final ValueChanged<bool> onChanged;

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
          for (final o in options)
            GestureDetector(
              onTap: () => onChanged(o.$2),
              child: AnimatedContainer(
                duration: Motion.hover,
                curve: Motion.settle,
                height: 30,
                padding: const EdgeInsets.symmetric(horizontal: Space.x3),
                decoration: BoxDecoration(
                  color: value == o.$2 ? c.ink : Colors.transparent,
                  borderRadius: BorderRadius.circular(Radii.sm - 1),
                ),
                child: Center(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: Text(
                      o.$1,
                      style: Type.tiny(c).copyWith(color: value == o.$2 ? c.paper : c.ink3),
                    ),
                  ),
              ),
            ),
        ],
      ),
    );
  }
}

class _StepButton extends StatefulWidget {
  const _StepButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  State<_StepButton> createState() => _StepButtonState();
}

class _StepButtonState extends State<_StepButton> {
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
            color: _hover ? c.paperSunk : Colors.transparent,
          ),
          child: Icon(widget.icon, size: 18, color: _hover ? c.ink : c.ink3),
        ),
      ),
    );
  }
}

extension on _CalendarViewState {
  /// 窄屏周视图：按天纵向排列。
  Widget _weekList(AppColors c, String start, Map<String, List<CalendarEntry>> byDate) {
    return Column(
      children: [
        for (var i = 0; i < 7; i++)
          Builder(
            builder: (context) {
              final date = addDaysIso(start, i);
              final entries = byDate[date] ?? const <CalendarEntry>[];
              final isToday = date == todayIso();
              return Padding(
                padding: const EdgeInsets.only(bottom: Space.x4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          '${shortDateNumeric(date)} ${weekdayFull(date)}',
                          style: Type.label(c).copyWith(
                            color: isToday ? c.accent : c.ink3,
                          ),
                        ),
                        if (isToday) ...[
                          const SizedBox(width: Space.x2),
                          Text('今天', style: Type.tiny(c).copyWith(color: c.accent)),
                        ],
                        const Spacer(),
                        if (entries.isEmpty)
                          Text('无安排', style: Type.tiny(c).copyWith(color: c.ink4)),
                      ],
                    ),
                    const SizedBox(height: Space.x2),
                    Container(
                      decoration: BoxDecoration(
                        border: Border(left: BorderSide(color: c.line, width: 1)),
                      ),
                      padding: const EdgeInsets.only(left: Space.x3),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final e in entries)
                            _WeekRow(
                              entry: e,
                              colors: c,
                              onTap: () async {
                                if (e.id != null && !e.isEvent) {
                                  await TaskDetailPage.show(
                                    context,
                                    widget.state,
                                    widget.toast,
                                    e.id!,
                                  );
                                }
                              },
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}

/// 周列表里的一条。标题单行、可读全，前方用色条区分类型。
class _WeekRow extends StatelessWidget {
  const _WeekRow({required this.entry, required this.colors, required this.onTap});

  final CalendarEntry entry;
  final AppColors colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final closed = entry.status == TaskStatus.completed || entry.status == TaskStatus.canceled;
    final color = entry.isEvent
        ? c.focus
        : entry.status == TaskStatus.completed
            ? c.ok
            : entry.status == TaskStatus.canceled
                ? c.lineStrong
                : c.ink4;

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.x2),
        child: Row(
          children: [
            Container(width: 2, height: 14, color: color),
            const SizedBox(width: Space.x3),
            if (!entry.allDay && entry.startAt != null) ...[
              Text(
                clockTime(entry.startAt),
                style: Type.tiny(c).copyWith(color: c.ink4, fontFeatures: const []),
              ),
              const SizedBox(width: Space.x3),
            ],
            Expanded(
              child: Text(
                entry.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Type.small(c).copyWith(
                  color: closed ? c.ink3 : c.ink2,
                  decoration: closed ? TextDecoration.lineThrough : null,
                  decorationColor: c.ink4,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
