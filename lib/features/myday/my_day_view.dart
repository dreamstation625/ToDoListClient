import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/refresh_feedback.dart';
import '../../app/revision_refresh.dart';
import '../../data/api_client.dart';
import '../../data/datetime.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/refresh_button.dart';
import '../../design/tokens.dart';
import '../connect/connect_page.dart';
import '../tasks/quick_add.dart';
import '../tasks/task_detail.dart';
import '../tasks/task_row.dart';
import '../../app/home_shell.dart';
import '../../app/toast.dart';

/// 「我的一天」里分组的来源。
enum _GroupMode { scheduled, picked }

/// 我的一天。
///
/// 首页要回答的问题只有一个：今天该做什么。所以这一页没有欢迎语、
/// 没有统计卡片、没有「最近活动」。三段结构：
///   日期 → 逾期（如果有）→ 今天的任务。
///
/// 逾期单独成组并置顶：混在今日任务里，用户会误以为那是今天要做的事，
/// 而实际上它已经迟了。两组之间的间距是这一页唯一被刻意加大的空隙。
class MyDayView extends StatefulWidget {
  const MyDayView({
    super.key,
    required this.state,
    required this.toast,
    this.onOpenSettings,
    this.onOpenSearch,
    this.onOpenNotifications,
    this.unread = 0,
  });

  final AppState state;
  final ToastCenter toast;

  /// 手机端没有侧栏，设置入口由外壳注入，避免这一页直接依赖路由。
  final VoidCallback? onOpenSettings;

  /// 搜索入口。宽屏靠 Ctrl+K，手机没有键盘，必须在页面上给一个。
  final VoidCallback? onOpenSearch;

  /// 通知入口。同样只有窄屏放在这里，宽屏用左侧导航轨。
  final VoidCallback? onOpenNotifications;

  /// 未读数，用于页头红点。
  final int unread;

  @override
  State<MyDayView> createState() => _MyDayViewState();
}

class _MyDayViewState extends State<MyDayView>
    with AutomaticKeepAliveClientMixin, RevisionRefresh<MyDayView> {
  MyDay? _day;
  bool _loading = true;
  bool _refreshing = false;
  String? _error;
  String? _pendingId;
  bool _carryOverDismissed = false;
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

  /// 别处写入（新建任务、保存详情、切换账号等）后静默重取，
  /// 不把列表闪成「载入中」。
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
    try {
      // 走缓存回退：联网失败时如果本机有上次的快照，仍然显示出来
      // 并标注「离线」，而不是把整页变成错误提示。
      //
      // 缓存键带上日期：昨天的快照不能拿来当今天用，
      // 「我的一天」本身就是按日期变化的视图。
      final day = await widget.state.cached<MyDay>(
        key: 'my-day:${todayIso()}',
        // 一次请求同时拿到「模型」与「要缓存的原始响应」：
        // 缓存存原始 JSON，解析成模型只是顺便。
        fetch: () async {
          final raw = await widget.state.api.myDayRaw();
          return (value: MyDay.fromJson(raw), snapshot: raw);
        },
        decode: (json) => MyDay.fromJson((json as Map).cast<String, dynamic>()),
      );
      if (!mounted || seq != _loadSeq) return null;
      setState(() {
        _day = day;
        _loading = false;
        _error = null;
      });
      return null;
    } catch (e) {
      if (!mounted || seq != _loadSeq) return null;
      final msg = _friendlyLoadError(e);
      if (silent && _day != null) {
        // 静默重取失败时保留已显示的内容，只把错误交给调用方提示。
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

  Future<void> _refresh() async {
    await _load(silent: true);
    if (mounted && _error == null && !widget.state.showingCache) {
      unawaited(widget.state.syncReminders());
    }
  }

  /// 手动刷新按钮：按钮自身转圈，不替换列表内容。
  Future<void> _manualRefresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    final error = await _load(silent: true);
    if (!mounted) return;
    setState(() => _refreshing = false);
    if (error == null && !widget.state.showingCache) {
      unawaited(widget.state.syncReminders());
    }
    showRefreshResult(widget.state, widget.toast, error);
  }

  /// 把「离线且没有缓存」翻译成用户能理解的一句话。
  ///
  /// 原始异常是 `SocketException: ...`，对用户毫无意义；而直接说
  /// 「加载失败」又没告诉他能做什么。文档第 6 节要求「对未缓存的内容
  /// 显示原因」，所以这里说清两件事：为什么没有、该怎么办。
  static String _friendlyLoadError(Object e) {
    if (e is ApiException && e.status == 0) {
      return '连不上服务，本页还没有缓存。';
    }
    return e.toString();
  }

  Future<void> _toggle(MyDayItem item) async {
    if (_pendingId != null) return;
    setState(() => _pendingId = item.task.id);
    try {
      final next = item.task.status == TaskStatus.completed
          ? await widget.state.api.reopen(item.task.id)
          : await widget.state.api.complete(item.task.id);
      bumpOwn(remindersChanged: true);
      if (!mounted) return;
      // 就地替换，不整页刷新：列表闪一下会让人怀疑「是不是漏了一条」。
      setState(() {
        _day = _replaceTask(_day!, next);
        _pendingId = null;
      });
      if (next.status == TaskStatus.completed) {
        widget.toast.success('已完成');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _pendingId = null);
      widget.toast.error(e.toString());
      // 会话失效要走重新登录，而不是留一条「会话已失效」的提示就当没事。
      if (e is ApiException && e.isUnauthorized) {
        await widget.state.handleUnauthorized();
      }
    }
  }

  Future<void> _start(MyDayItem item) async {
    if (_pendingId != null) return;
    setState(() => _pendingId = item.task.id);
    try {
      final next = await widget.state.api.start(item.task.id);
      if (!mounted) return;
      setState(() {
        _day = _replaceTask(_day!, next);
        _pendingId = null;
      });
      bumpOwn();
    } catch (e) {
      if (!mounted) return;
      setState(() => _pendingId = null);
      widget.toast.error(e.toString());
    }
  }

  /// 「今天不做」。只压制当天的自动展示，第二天仍在区间内会重新出现。
  Future<void> _dismiss(MyDayItem item) async {
    try {
      final day = await widget.state.api.myDayDismiss(item.task.id);
      if (!mounted) return;
      setState(() => _day = day);
      widget.toast.show('今天不再显示');
    } catch (e) {
      if (!mounted) return;
      widget.toast.error(e.toString());
    }
  }

  /// 移出手动加入的那一条。只撤销「今天做」的记录，任务本身还在原项目。
  Future<void> _unpick(MyDayItem item) async {
    try {
      final day = await widget.state.api.myDayRemove(item.task.id);
      bumpOwn();
      if (!mounted) return;
      setState(() => _day = day);
      widget.toast.success('已移出今天');
    } catch (e) {
      if (!mounted) return;
      widget.toast.error(e.toString());
    }
  }

  Future<void> _carryAll() async {
    final day = _day;
    if (day == null || day.carriedOver.isEmpty) return;
    try {
      final next = await widget.state.api.carryOver(
        from: addDaysIso(todayIso(), -1),
        to: todayIso(),
        taskIds: day.carriedOver.map((e) => e.task.id).toList(),
      );
      bumpOwn(remindersChanged: true);
      if (!mounted) return;
      setState(() {
        _day = next;
        _carryOverDismissed = true;
      });
      widget.toast.success('已搬到今天');
    } catch (e) {
      if (!mounted) return;
      widget.toast.error(e.toString());
    }
  }

  static MyDay _replaceTask(MyDay day, Task next) {
    return MyDay(
      date: day.date,
      items: day.items.map((e) => e.task.id == next.id ? MyDayItem(task: next, sources: e.sources, picked: e.picked) : e).toList(),
      scheduledCount: day.scheduledCount,
      overdueCount: day.overdueCount,
      overdueTotal: day.overdueTotal,
      hasMoreOverdue: day.hasMoreOverdue,
      carriedOver: day.carriedOver,
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final t = AppTheme.of(context);
    final c = t.colors;
    final width = MediaQuery.sizeOf(context).width;
    final pad = _pagePadding(width);

    return RefreshIndicator(
      onRefresh: _refresh,
      color: c.ink,
      backgroundColor: c.surface,
      child: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: EdgeInsets.only(
              left: pad,
              right: pad,
              top: width >= 900 ? Space.x10 : Space.x7,
            ),
            sliver: SliverToBoxAdapter(
              child: _Header(
                day: _day,
                loading: _loading,
                refreshing: _refreshing,
                onNew: () => _showQuickAdd(context),
                onRefresh: _manualRefresh,
                onOpenSettings: widget.onOpenSettings ?? () {},
                onOpenSearch: widget.onOpenSearch ?? () {},
                onOpenNotifications: widget.onOpenNotifications ?? () {},
                unread: widget.unread,
              ),
            ),
          ),
          // 离线横幅：展示的是缓存时必须说清「这不是最新的」。
          // 没有这条，用户会以为昨天改的东西没生效，或者以为任务被删了。
          if (!_loading && _error == null && widget.state.showingCache)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(pad, Space.x3, pad, 0),
              sliver: SliverToBoxAdapter(
                child: _OfflineBanner(
                  syncedAt: widget.state.lastSyncedAt,
                  onRetry: _refresh,
                ),
              ),
            ),
          if (_error != null)
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: pad, vertical: Space.x6),
              sliver: SliverToBoxAdapter(child: _ErrorBlock(message: _error!, onRetry: _load)),
            )
          else if (_loading)
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: pad, vertical: Space.x9),
              sliver: SliverToBoxAdapter(child: Text('载入中', style: Type.label(c))),
            )
          else if ((_day?.items.isEmpty ?? true) && !_hasCarryOver)
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: pad, vertical: Space.x9),
              sliver: SliverToBoxAdapter(child: _EmptyState(onNew: () => _showQuickAdd(context))),
            )
          else ...[
            if (_hasCarryOver)
              SliverPadding(
                padding: EdgeInsets.only(left: pad, right: pad, top: Space.x5),
                sliver: SliverToBoxAdapter(
                  child: _CarryOverBanner(
                    count: _day!.carriedOver.length,
                    onCarry: _carryAll,
                    onIgnore: () => setState(() => _carryOverDismissed = true),
                  ),
                ),
              ),
            if (_day!.overdue.isNotEmpty)
              _group(
                pad: pad,
                title: '逾期',
                count: _day!.overdue.length,
                items: _day!.overdue,
                first: true,
              ),
            if (_day!.scheduled.isNotEmpty)
              _group(
                pad: pad,
                title: '今天',
                count: _day!.scheduled.length,
                items: _day!.scheduled,
                first: _day!.overdue.isEmpty,
              ),
            if (_day!.picked.isNotEmpty)
              _group(
                pad: pad,
                title: '手动加入',
                count: _day!.picked.length,
                items: _day!.picked,
                first: _day!.overdue.isEmpty && _day!.scheduled.isEmpty,
                mode: _GroupMode.picked,
              ),
            if (_day!.hasMoreOverdue)
              SliverPadding(
                padding: EdgeInsets.only(left: pad, right: pad, top: Space.x4),
                sliver: SliverToBoxAdapter(
                  child: Text(
                    '还有 ${_day!.overdueTotal - _day!.overdueCount} 条逾期未显示',
                    style: Type.small(c),
                  ),
                ),
              ),
            // 底部留白要盖住悬浮按钮或底部导航，否则最后一条任务被压住够不到。
            SliverToBoxAdapter(child: SizedBox(height: kBottomInset(context))),
          ],
        ],
      ),
    );
  }

  bool get _hasCarryOver =>
      !_carryOverDismissed && (_day?.carriedOver.isNotEmpty ?? false);

  Widget _group({
    required double pad,
    required String title,
    required int count,
    required List<MyDayItem> items,
    required bool first,
    _GroupMode mode = _GroupMode.scheduled,
  }) {
    final c = AppTheme.of(context).colors;
    return SliverPadding(
      padding: EdgeInsets.only(
        left: pad,
        right: pad,
        top: first ? Space.x7 : Space.x8,
      ),
      sliver: SliverList(
        delegate: SliverChildListDelegate([
          // 组头：一条细线与一个小写标签。用线而不是色块分隔，
          // 是为了让列表看起来是「同一份文件的几节」而不是几张卡片。
          Container(
            padding: const EdgeInsets.only(bottom: Space.x2),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.ink4, width: 1)),
            ),
            child: Row(
              children: [
                Text(title, style: Type.label(c)),
                const Spacer(),
                Text('$count', style: Type.tiny(c).copyWith(color: c.ink3)),
              ],
            ),
          ),
          ...items.map(
            (item) => TaskRow(
              key: ValueKey(item.task.id),
              task: item.task,
              busy: _pendingId == item.task.id,
              onOpen: () => _openDetail(context, item.task.id),
              onToggle: () => _toggle(item),
              onStart: () => _start(item),
              showSchedule: true,
              showDismiss: true,
              dismissTooltip: mode == _GroupMode.picked ? '移出今天' : '今天不做',
              onDismiss: () => mode == _GroupMode.picked
                  ? _unpick(item)
                  : _dismiss(item),
            ),
          ),
        ]),
      ),
    );
  }

  double _pagePadding(double width) {
    if (width >= 1200) return Space.x9;
    if (width >= 700) return Space.x6;
    return Space.x4;
  }

  Future<void> _showQuickAdd(BuildContext context) async {
    // 新建成功会调 bumpRevision，本页通过 RevisionRefresh 静默重取。
    await QuickAddSheet.show(
      context,
      widget.state,
      widget.toast,
      pickToday: true,
    );
  }

  Future<void> _openDetail(BuildContext context, String taskId) async {
    // 详情里的保存、完成、删除都会 bumpRevision，回来后数据已自动刷新。
    await TaskDetailPage.show(context, widget.state, widget.toast, taskId);
  }
}

/// 顶部：日期 + 大标题 + 进度。
///
/// 用一个很大的衬线标题给出「今天」这个锚点，右侧是已完成比例。
/// 进度用一根 1px 的线表示，不用圆环也不用百分比大字——
/// 「今天过得怎么样」不需要精确到个位数。
class _Header extends StatelessWidget {
  const _Header({
    required this.day,
    required this.loading,
    required this.refreshing,
    required this.onNew,
    required this.onRefresh,
    required this.onOpenSettings,
    required this.onOpenSearch,
    required this.onOpenNotifications,
    required this.unread,
  });

  final MyDay? day;
  final bool loading;
  final bool refreshing;
  final VoidCallback onNew;
  final VoidCallback onRefresh;
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenSearch;
  final VoidCallback onOpenNotifications;

  /// 未读数。0 时不显示红点。
  final int unread;

  @override
  Widget build(BuildContext context) {
    final t = AppTheme.of(context);
    final c = t.colors;
    final wide = MediaQuery.sizeOf(context).width >= 700;
    final today = todayIso();

    final total = day?.items.length ?? 0;
    final done = day?.items.where((e) => e.task.status == TaskStatus.completed).length ?? 0;
    final progress = total == 0 ? 0.0 : done / total;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              '${weekdayFull(today)} · ${shortDate(today)}',
              style: Type.label(c),
            ),
            const Spacer(),
            // 搜索、通知、设置放在日期同一行靠右：三者都不是主流程，
            // 但都需要在手机上可达，塞进标题行不占额外高度。
            if (!wide) ...[
              RefreshButton(
                onPressed: onRefresh,
                busy: refreshing,
                height: 32,
                borderless: true,
              ),
              const SizedBox(width: Space.x1),
              _HeaderIcon(
                icon: Icons.search_rounded,
                tooltip: '搜索',
                onTap: onOpenSearch,
              ),
              const SizedBox(width: Space.x1),
              _HeaderIcon(
                icon: Icons.notifications_none_rounded,
                tooltip: '通知',
                badge: unread,
                onTap: onOpenNotifications,
              ),
              const SizedBox(width: Space.x1),
              _HeaderIcon(
                icon: Icons.settings_outlined,
                tooltip: '设置',
                onTap: onOpenSettings,
              ),
            ],
          ],
        ),
        const SizedBox(height: Space.x3),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            // 标题与计数按**基线**对齐，不是按盒子底边。
            //
            // 两者字号差得很大（displayMedium vs tiny），行高也不同，
            // 用 end 对齐会让底边贴在一起而字形底部错开——实测「0」
            // 比「今天」高了 21px，看起来像数字飘着。
            // 基线对齐是排版里正确的做法：底部对齐的是字形，不是盒子。
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Expanded(
                    child: Text(
                      '今天',
                      style: (wide ? Type.displayLarge(c) : Type.displayMedium(c)),
                    ),
                  ),
                  if (!loading && total > 0)
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: '$done', style: Type.numeral(c)),
                          TextSpan(
                            text: ' / $total 已完成',
                            style: Type.tiny(c).copyWith(color: c.ink3),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (!wide)
              Padding(
                padding: const EdgeInsets.only(left: Space.x3),
                child: _NewButton(onTap: onNew, compact: true),
              ),
          ],
        ),
        if (wide) ...[
          const SizedBox(height: Space.x4),
          Row(
            children: [
              _NewButton(onTap: onNew),
              const SizedBox(width: Space.x2),
              RefreshButton(
                onPressed: onRefresh,
                busy: refreshing,
                showLabel: true,
                height: 36,
              ),
            ],
          ),
        ],
        if (!loading && total > 0) ...[
          const SizedBox(height: Space.x5),
          // 1px 进度线。完成时用 spring 曲线扫过去，这是这一页唯一
          // 允许「有点愉悦」的动效——它对应的是「我做完了一件事」。
          ClipRRect(
            borderRadius: BorderRadius.circular(Radii.full),
            child: Stack(
              children: [
                Container(height: 1, color: c.line),
                AnimatedFractionallySizedBox(
                  duration: Motion.expand,
                  curve: Motion.spring,
                  widthFactor: progress,
                  alignment: Alignment.centerLeft,
                  child: Container(height: 1, color: c.accent),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _NewButton extends StatefulWidget {
  const _NewButton({required this.onTap, this.compact = false});

  final VoidCallback onTap;
  final bool compact;

  @override
  State<_NewButton> createState() => _NewButtonState();
}

class _NewButtonState extends State<_NewButton> {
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
        child: AnimatedContainer(
          duration: Motion.hover,
          curve: Motion.settle,
          height: 36,
          padding: EdgeInsets.symmetric(horizontal: widget.compact ? Space.x2 : Space.x4),
          decoration: BoxDecoration(
            border: Border.all(color: _hover ? c.ink : c.line),
            borderRadius: BorderRadius.circular(Radii.sm),
            color: _hover ? c.paperSunk : Colors.transparent,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.add_rounded, size: 16, color: _hover ? c.ink : c.ink2),
              if (!widget.compact) ...[
                const SizedBox(width: Space.x2),
                Text(
                  '新建任务',
                  style: Type.small(c).copyWith(color: _hover ? c.ink : c.ink2),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CarryOverBanner extends StatelessWidget {
  const _CarryOverBanner({
    required this.count,
    required this.onCarry,
    required this.onIgnore,
  });

  final int count;
  final VoidCallback onCarry;
  final VoidCallback onIgnore;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Container(
      padding: const EdgeInsets.fromLTRB(Space.x4, Space.x3, Space.x3, Space.x3),
      decoration: BoxDecoration(
        color: c.accentSoft,
        // 只有左边一道 2px 强调色。整块填色会让它看起来像错误提示。
        border: Border(left: BorderSide(color: c.accent, width: 2)),
        borderRadius: const BorderRadius.only(
          topRight: Radius.circular(Radii.sm),
          bottomRight: Radius.circular(Radii.sm),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '昨天有 $count 条没做完',
                  style: Type.small(c).copyWith(color: c.accentInk, fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 2),
                Text('不搬的会留在原项目，不会丢。', style: Type.tiny(c)),
              ],
            ),
          ),
          TextButton(
            onPressed: onIgnore,
            style: TextButton.styleFrom(
              minimumSize: const Size(56, 36),
              foregroundColor: c.ink3,
            ),
            child: Text('忽略', style: Type.tiny(c).copyWith(color: c.ink3)),
          ),
          const SizedBox(width: Space.x1),
          TextButton(
            onPressed: onCarry,
            style: TextButton.styleFrom(
              minimumSize: const Size(88, 36),
              backgroundColor: c.ink,
              foregroundColor: c.paper,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.sm)),
            ),
            child: Text('全部搬过来', style: Type.tiny(c).copyWith(color: c.paper)),
          ),
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.onNew});

  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(width: Space.x8, height: 1, color: c.ink4),
        const SizedBox(height: Space.x5),
        Text('今天没有安排', style: Type.displaySmall(c).copyWith(color: c.ink2)),
        const SizedBox(height: Space.x3),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Text(
            '从项目里挑几条，或新建一条任务。',
            style: Type.bodyDim(c),
          ),
        ),
        const SizedBox(height: Space.x5),
        PrimaryButton(label: '写一条', onTap: onNew),
      ],
    );
  }
}

class _ErrorBlock extends StatelessWidget {
  const _ErrorBlock({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(message, style: Type.body(c).copyWith(color: c.danger)),
        const SizedBox(height: Space.x3),
        TextButton(
          onPressed: onRetry,
          style: TextButton.styleFrom(
            minimumSize: const Size(72, 36),
            padding: EdgeInsets.zero,
            alignment: Alignment.centerLeft,
            foregroundColor: c.ink2,
          ),
          child: Text('重试', style: Type.small(c)),
        ),
      ],
    );
  }
}

/// 页头上的小图标按钮。与任务行里的动作按钮同样大小，
/// 保证「同一层级的点击目标尺寸一致」。
class _HeaderIcon extends StatefulWidget {
  const _HeaderIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.badge = 0,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  /// 未读数。0 时不画点。
  final int badge;

  @override
  State<_HeaderIcon> createState() => _HeaderIconState();
}

class _HeaderIconState extends State<_HeaderIcon> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: widget.onTap,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(Radii.sm),
                  color: _hover ? c.paperSunk : Colors.transparent,
                ),
                child: Icon(widget.icon, size: 17, color: _hover ? c.ink : c.ink3),
              ),
              // 未读点压在图标右上角。只画一个 5px 的点不写数字：
              // 页头这三个图标挨得很近，数字会把它们挤开。
              if (widget.badge > 0)
                Positioned(
                  right: 6,
                  top: 6,
                  child: Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: c.accent,
                      shape: BoxShape.circle,
                      border: Border.all(color: c.paper, width: 1),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「显示的是离线缓存」提示条。
///
/// 设计上刻意做得轻：一条细边 + 一行小字，不抢内容。但必须存在——
/// 断网时如果界面和平时一模一样，用户会以为数据是实时的，
/// 于是把「昨天改的没同步」当成 bug 报上来。
class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner({required this.syncedAt, required this.onRetry});

  final DateTime? syncedAt;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    // 「刚刚同步的内容」比「显示 刚刚 同步的内容」顺；中文里时间状语
    // 与动词之间不该有空格。时间短语整体作为定语时也不加「的」，
    // 保持提示条短。
    final when = syncedAt == null ? '较早前' : _ago(syncedAt!);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Space.x3, vertical: Space.x2),
      decoration: BoxDecoration(
        color: c.warnSoft,
        borderRadius: BorderRadius.circular(Radii.sm),
        border: Border.all(color: c.warn.withValues(alpha: 0.24)),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off_rounded, size: 14, color: c.warn),
          const SizedBox(width: Space.x2),
          Expanded(
            child: Text(
              '离线 · 同步于 $when，改动需联网',
              style: Type.tiny(c).copyWith(color: c.warn, height: 1.4),
            ),
          ),
          GestureDetector(
            onTap: onRetry,
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.only(left: Space.x2),
              child: Text('重试', style: Type.tiny(c).copyWith(color: c.warn)),
            ),
          ),
        ],
      ),
    );
  }

  /// 相对时间。超过一天就直接说「1 天前」，不再细到小时——
  /// 离线一天以上时，精确到小时没有意义。
  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return '刚刚';
    if (d.inMinutes < 60) return '${d.inMinutes} 分钟前';
    if (d.inHours < 24) return '${d.inHours} 小时前';
    return '${d.inDays} 天前';
  }
}
