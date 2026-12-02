import 'package:flutter/material.dart';

import 'app_state.dart';
import 'toast.dart';
import '../design/app_theme.dart';
import '../design/tokens.dart';
import '../features/calendar/calendar_view.dart';
import '../features/myday/my_day_view.dart';
import '../features/projects/project_page.dart';
import '../features/settings/settings_view.dart';
import '../features/stats/stats_view.dart';
import '../features/tasks/quick_add.dart';

/// 应用主框架。
///
/// 布局按文档第 2 节：Windows 用「项目导航 + 列表 + 详情」三栏，
/// 窗口变窄时收起导航，最后收成单栏。手机上主导航在底部，
/// 因为拇指够不到顶部左角。
class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.state, required this.toast});

  final AppState state;
  final ToastCenter toast;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;

  /// 项目页当前选中的项目。null 表示看项目列表。
  String? _projectId;

  final _titles = const ['我的一天', '项目', '日历', '统计', '设置'];

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final width = MediaQuery.sizeOf(context).width;
    final useRail = width >= 1100;
    final useBottomBar = width < 760;

    final content = IndexedStack(
      index: _tab,
      children: [
        MyDayView(
          state: widget.state,
          toast: widget.toast,
          onOpenSettings: () => setState(() => _tab = 4),
        ),
        ProjectPage(
          state: widget.state,
          toast: widget.toast,
          projectId: _projectId,
          onSelectProject: (id) => setState(() {
            _projectId = id;
            _tab = 1;
          }),
        ),
        CalendarView(state: widget.state, toast: widget.toast),
        StatsView(state: widget.state),
        SettingsView(state: widget.state, toast: widget.toast),
      ],
    );

    return Scaffold(
      backgroundColor: c.paper,
      body: SafeArea(
        bottom: false,
        child: Row(
          children: [
            if (useRail)
              _NavRail(
                tab: _tab,
                titles: _titles,
                state: widget.state,
                onSelect: (i) => setState(() => _tab = i),
                onNew: () => _quickAdd(context),
              ),
            Expanded(child: content),
          ],
        ),
      ),
      bottomNavigationBar: useBottomBar
          ? _BottomBar(
              tab: _tab,
              titles: _titles,
              onSelect: (i) => setState(() => _tab = i),
              onNew: () => _quickAdd(context),
            )
          : null,
      floatingActionButton: useBottomBar
          ? null
          : FloatingActionButton(
              onPressed: () => _quickAdd(context),
              backgroundColor: c.ink,
              foregroundColor: c.paper,
              elevation: 0,
              highlightElevation: 0,
              tooltip: '新建任务',
              child: const Icon(Icons.add_rounded, size: 22),
            ),
    );
  }

  void _quickAdd(BuildContext context) {
    QuickAddSheet.show(context, widget.state, widget.toast, projectId: _projectId);
  }
}

/// 左侧导航轨。宽屏用，一列图标 + 文字。
class _NavRail extends StatelessWidget {
  const _NavRail({
    required this.tab,
    required this.titles,
    required this.state,
    required this.onSelect,
    required this.onNew,
  });

  final int tab;
  final List<String> titles;
  final AppState state;
  final ValueChanged<int> onSelect;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    const icons = [
      Icons.wb_sunny_outlined,
      Icons.folder_outlined,
      Icons.calendar_today_outlined,
      Icons.bar_chart_rounded,
      Icons.settings_outlined,
    ];

    return Container(
      width: 208,
      decoration: BoxDecoration(
        color: c.paperSunk,
        border: Border(right: BorderSide(color: c.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.x4, Space.x4, Space.x4, Space.x5),
            child: Row(
              children: [
                Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: c.ink,
                    borderRadius: BorderRadius.circular(Radii.sm),
                  ),
                  child: Icon(Icons.check_rounded, size: 16, color: c.paper),
                ),
                const SizedBox(width: Space.x2),
                Text('待办', style: Type.title(c).copyWith(fontFamily: Type.display, fontFamilyFallback: Type.displayFallback)),
              ],
            ),
          ),
          for (var i = 0; i < titles.length; i++)
            _RailItem(
              label: titles[i],
              icon: icons[i],
              active: tab == i,
              onTap: () => onSelect(i),
            ),
          const SizedBox(height: Space.x4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.x2),
            child: Divider(color: c.lineSoft, height: 1),
          ),
          const SizedBox(height: Space.x3),
          _RailItem(
            label: '新建任务',
            icon: Icons.add_rounded,
            active: false,
            quiet: true,
            onTap: onNew,
          ),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.x4, Space.x3, Space.x4, Space.x4),
            child: Row(
              children: [
                Container(
                  width: 22,
                  height: 22,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: c.line, shape: BoxShape.circle),
                  child: Text(
                    (state.username ?? '?').substring(0, 1).toUpperCase(),
                    style: Type.tiny(c).copyWith(color: c.ink2, fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: Space.x2),
                Expanded(
                  child: Text(
                    state.username ?? '',
                    style: Type.tiny(c),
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

class _RailItem extends StatefulWidget {
  const _RailItem({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
    this.quiet = false,
  });

  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;
  final bool quiet;

  @override
  State<_RailItem> createState() => _RailItemState();
}

class _RailItemState extends State<_RailItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final fg = widget.active ? c.ink : widget.quiet ? c.ink3 : c.ink2;

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: Motion.hover,
          curve: Motion.settle,
          margin: const EdgeInsets.symmetric(horizontal: Space.x2, vertical: 1),
          padding: const EdgeInsets.symmetric(horizontal: Space.x2),
          height: 36,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Radii.sm),
            color: widget.active
                ? c.ink.withValues(alpha: 0.07)
                : _hover
                    ? c.ink.withValues(alpha: 0.045)
                    : Colors.transparent,
          ),
          child: Row(
            children: [
              // 激活态左侧一道短竖线。比整块高亮更轻，也更像页码标记。
              SizedBox(
                width: 10,
                child: widget.active
                    ? Align(
                        alignment: Alignment.centerLeft,
                        child: Container(
                          width: 2,
                          height: 14,
                          decoration: BoxDecoration(
                            color: c.accent,
                            borderRadius: BorderRadius.circular(Radii.full),
                          ),
                        ),
                      )
                    : null,
              ),
              Icon(widget.icon, size: 17, color: fg),
              const SizedBox(width: Space.x3),
              Text(
                widget.label,
                style: Type.small(c).copyWith(
                  color: fg,
                  fontWeight: widget.active ? FontWeight.w500 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 底部导航的高度（不含系统手势区）。
///
/// 单独抽成常量给滚动视图用：页面底部的留白必须知道这个值，
/// 否则最后一条内容会被导航栏压住，用户滚到底也点不到。
const double kBottomBarHeight = 56;

/// 滚动内容底部要留出的空间。
///
/// 底部导航是 Scaffold 的 bottomNavigationBar，它**不参与 body 的布局**，
/// 而是叠在 body 之上。所以页面自己的滚动区域必须显式让出这段高度，
/// 否则最后一条内容永远被压在导航栏下面——表现是「滚到底也点不到」。
///
/// 计算包含三部分：导航高度、系统手势区、一段视觉余量。
double kBottomInset(BuildContext context) {
  final mq = MediaQuery.of(context);
  // 窄屏才有底部导航；宽屏由 Scaffold 的 FAB 承担新建，导航不存在。
  final hasBar = mq.size.width < 760;
  return (hasBar ? kBottomBarHeight : 0) + mq.padding.bottom + Space.x6;
}

/// 底部导航。手机用。
///
/// 只放四个主入口加一个「新建」。设置挪进「我的一天」的右上角，
/// 因为它在手机上不是高频目标，占着一个底部位置不划算。
class _BottomBar extends StatelessWidget {
  const _BottomBar({
    required this.tab,
    required this.titles,
    required this.onSelect,
    required this.onNew,
  });

  final int tab;
  final List<String> titles;
  final ValueChanged<int> onSelect;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    const icons = [
      Icons.wb_sunny_outlined,
      Icons.folder_outlined,
      Icons.calendar_today_outlined,
      Icons.bar_chart_rounded,
    ];

    return Container(
      decoration: BoxDecoration(
        color: c.paper,
        border: Border(top: BorderSide(color: c.line)),
      ),
      padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
      child: SizedBox(
        height: kBottomBarHeight,
        child: Row(
          children: [
            for (var i = 0; i < 4; i++)
              Expanded(
                child: Semantics(
                  button: true,
                  selected: tab == i,
                  label: titles[i],
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onSelect(i),
                    child: _BottomItem(
                      label: titles[i],
                      icon: icons[i],
                      active: tab == i,
                    ),
                  ),
                ),
              ),
            Expanded(
              // 必须有可访问名称：这一格只有图标，读屏器会说「按钮」
              // 而不知道是干什么的。加 Semantics 而不是 Tooltip——
              // Tooltip 在触屏上要点住才出现，对读屏没用。
              child: Semantics(
                button: true,
                label: '新建任务',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onNew,
                  child: Center(
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: c.ink,
                        borderRadius: BorderRadius.circular(Radii.sm),
                      ),
                      child: Icon(Icons.add_rounded, size: 20, color: c.paper),
                    ),
                  ),
                ),
              ),
            ),

          ],
        ),
      ),
    );
  }
}

class _BottomItem extends StatelessWidget {
  const _BottomItem({required this.label, required this.icon, required this.active});

  final String label;
  final IconData icon;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final fg = active ? c.ink : c.ink3;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, size: 19, color: fg),
        const SizedBox(height: 2),
        Text(
          label,
          style: Type.tiny(c).copyWith(color: fg, fontSize: 10.5),
        ),
      ],
    );
  }
}
