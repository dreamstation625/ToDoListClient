import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'app_state.dart';
import 'toast.dart';
import 'version_label.dart';
import '../design/app_theme.dart';
import '../design/brand.dart';
import '../design/tokens.dart';
import '../features/calendar/calendar_view.dart';
import '../features/myday/my_day_view.dart';
import '../features/projects/project_page.dart';
import '../features/settings/settings_view.dart';
import '../features/stats/stats_view.dart';
import '../features/notifications/notifications_page.dart';
import '../features/search/search_page.dart';
import '../features/tasks/quick_add.dart';
import '../features/tasks/task_detail.dart';

/// 应用主框架。
///
/// 布局按文档第 2 节：Windows 用「项目导航 + 列表 + 详情」三栏，
/// 窗口变窄时收起导航，最后收成单栏。手机上主导航在底部，
/// 因为拇指够不到顶部左角。
class HomeShell extends StatefulWidget {
  const HomeShell({
    super.key,
    required this.state,
    required this.toast,
    this.initialTab = 0,
  });

  final AppState state;
  final ToastCenter toast;

  /// 启动时落在哪个标签。默认「我的一天」。
  ///
  /// 只给调试/截图用：`--auto-login --tab 1` 直接打开项目页，
  /// 省掉模拟点击侧栏那一步——合成点击在这台测试机上投递不稳，
  /// 而验证排版并不需要真的点一次导航。
  final int initialTab;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  late int _tab = widget.initialTab;

  /// 搜索是覆盖层而不是一个 tab。
  ///
  /// 原因：搜索是「临时跳出当前任务」的动作，做完要回到原来那一页。
  /// 做成 tab 就会打断用户所在位置的连续性，还得记住「我从哪来的」。
  bool _searchOpen = false;

  /// 通知中心同样做成覆盖层。
  bool _notificationsOpen = false;

  /// 未读数。进入主界面时拉一次，打开通知中心后刷新。
  /// 不轮询：为一个低频界面持续打网络不值得，而且会让「红点」
  /// 变成一个需要维护的实时状态。
  int _unread = 0;

  final _titles = const ['我的一天', '项目', '日历', '统计', '设置'];

  @override
  void initState() {
    super.initState();
    // 全局快捷键要脱离焦点树，所以要挂到 HardwareKeyboard 上。
    // 用 Shortcuts/Actions 包一层做不到：搜索框本身有焦点时，
    // Shortcuts 会先把按键交给文本框，Ctrl+K 就永远唤不出来。
    HardwareKeyboard.instance.addHandler(_onKey);
    _refreshUnread();

    // 点通知进来要直接落到那条任务上。分两种情况，这里都要接：
    // 冷启动时 pendingTask 在主框架建好之前就已经有值，必须主动读一次；
    // 应用在后台时点通知不会重建主框架，得靠监听后续的变化。
    widget.state.notifications.pendingTask.addListener(_onPendingTask);
    final pending = widget.state.notifications.takePendingTask();
    if (pending != null) _openTaskAfterFrame(pending);
  }

  void _onPendingTask() {
    final taskId = widget.state.notifications.takePendingTask();
    if (taskId != null) _openTaskAfterFrame(taskId);
  }

  /// 等这一帧画完再开详情。
  ///
  /// 冷启动路径上这里还在 initState 里，此时 Navigator 尚未挂载，
  /// 直接 push 会抛「no Navigator」；而且首次进主界面正忙着拉数据，
  /// 同一帧再叠一层路由容易和加载态互相盖住。
  void _openTaskAfterFrame(String taskId) {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 覆盖层先收掉：用户从通知点进来时不该停在搜索或通知中心上。
      setState(() {
        _searchOpen = false;
        _notificationsOpen = false;
      });
      // 再来一帧才 push。
      //
      // 详情现在是压栈页而不是弹窗，路由入场要参与这一帧的布局。
      // 和「拆覆盖层」挤在同一帧会抢同一个 Navigator 的更新，
      // 表现是路由推进去了但首帧定位不对（或者直接不出现）。
      // 弹窗没这个问题，所以原来的写法一直是对的——换了形态才需要这一帧。
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        TaskDetailPage.show(context, widget.state, widget.toast, taskId);
      });
    });
  }

  Future<void> _refreshUnread() async {
    try {
      final res = await widget.state.api.notifications();
      if (!mounted) return;
      setState(() => _unread = res.unread);
    } catch (_) {
      // 未读数拉不到就不显示红点，不影响主流程。
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    widget.state.notifications.pendingTask.removeListener(_onPendingTask);
    super.dispose();
  }

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final ctrl =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;

    // Esc：逐级退出。覆盖层优先，其次是压栈页面。
    //
    // 这一条必须在 ctrl 判断**之前**。原先的写法是
    // `if (!ctrl) return false;` 打头，于是 Esc 因为不带修饰键被直接
    // 挡掉——下面那段「Esc 关闭搜索」永远走不到，是个哑分支。
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_searchOpen) {
        setState(() => _searchOpen = false);
        return true;
      }
      if (_notificationsOpen) {
        setState(() => _notificationsOpen = false);
        _refreshUnread();
        return true;
      }
      // 项目详情等压栈页由 Navigator 管，这里只负责把 Esc 交给它。
      // 不再自己判断「在不在项目里」——那是上一层视图的状态，
      // 主框架不该知道。
      final nav = Navigator.of(context);
      if (nav.canPop()) {
        nav.maybePop();
        return true;
      }
      return false;
    }

    if (!ctrl) return false;

    // Ctrl/Cmd + K：搜索。与多数编辑器和笔记应用一致，
    // 用户不需要学一个新快捷键。
    if (event.logicalKey == LogicalKeyboardKey.keyK) {
      setState(() => _searchOpen = true);
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final width = MediaQuery.sizeOf(context).width;
    final useRail = width >= 1100;
    final useBottomBar = width < 760;

    final content = Stack(
      children: [
        IndexedStack(
          index: _tab,
          children: [
            MyDayView(
              state: widget.state,
              toast: widget.toast,
              unread: _unread,
              onOpenSettings: () => setState(() => _tab = 4),
              onOpenSearch: () => setState(() => _searchOpen = true),
              onOpenNotifications: () => setState(() => _notificationsOpen = true),
            ),
            ProjectPage(
              state: widget.state,
              toast: widget.toast,
            ),
            CalendarView(state: widget.state, toast: widget.toast),
            StatsView(state: widget.state, toast: widget.toast),
            SettingsView(state: widget.state, toast: widget.toast),
          ],
        ),
        // 覆盖层盖住整个内容区（不动导航），退出后仍在原页。
        if (_searchOpen)
          Positioned.fill(
            child: Material(
              color: c.paper,
              child: SearchPage(
                state: widget.state,
                toast: widget.toast,
                onClose: () => setState(() => _searchOpen = false),
              ),
            ),
          ),
        if (_notificationsOpen)
          Positioned.fill(
            child: Material(
              color: c.paper,
              child: NotificationsPage(
                state: widget.state,
                toast: widget.toast,
                onClose: () {
                  setState(() => _notificationsOpen = false);
                  _refreshUnread();
                },
              ),
            ),
          ),
      ],
    );

    final overlayOpen = _searchOpen || _notificationsOpen;

    return PopScope(
      // 只拦覆盖层。压栈页（项目详情等）有自己的一层路由，系统返回键
      // 会先交给它，根本走不到这里——不需要在这里为它开分支。
      //
      // 之前这里要额外判断「在不在项目详情里」，就是因为项目详情不是
      // 真路由而是主框架的一个状态位，返回时得靠主框架手动退回去。
      // 改成压栈后这段逻辑自然消失。
      canPop: !overlayOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        setState(() {
          if (_notificationsOpen) {
            _notificationsOpen = false;
            _refreshUnread();
          } else {
            _searchOpen = false;
          }
        });
      },
      child: Scaffold(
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
                  onSearch: () => setState(() => _searchOpen = true),
                  unread: _unread,
                  onNotifications: () =>
                      setState(() => _notificationsOpen = true),
                ),
              Expanded(child: content),
            ],
          ),
        ),
        bottomNavigationBar: useBottomBar && !overlayOpen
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
      ),
    );
  }

  void _quickAdd(BuildContext context) {
    // 新建成功后 QuickAddSheet 会 bumpRevision，各标签页由
    // RevisionRefresh 静默重取——不需要这里再知道当前是哪一页。
    QuickAddSheet.show(
      context,
      widget.state,
      widget.toast,
      // 主框架不再跟踪「当前项目」：项目详情是独立路由，新建任务
      // 在那边由详情页自己带 projectId。这里的快捷新建落到默认项目。
      projectId: null,
      // 在「我的一天」上点新建：用户就在今天这一页，新建出来的任务
      // 自然该出现在今天。
      pickToday: _tab == 0,
    );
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
    required this.onSearch,
    required this.unread,
    required this.onNotifications,
  });

  final int tab;
  final List<String> titles;
  final AppState state;
  final ValueChanged<int> onSelect;
  final VoidCallback onNew;
  final VoidCallback onSearch;
  final int unread;
  final VoidCallback onNotifications;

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
            padding: const EdgeInsets.fromLTRB(
              Space.x4,
              Space.x4,
              Space.x4,
              Space.x5,
            ),
            child: Row(
              children: [
                const BrandMark(size: 24),
                const SizedBox(width: Space.x2),
                Text(
                  '待办',
                  style: Type.title(c).copyWith(
                    fontFamily: Type.display,
                    fontFamilyFallback: Type.displayFallback,
                  ),
                ),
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
            label: '搜索',
            icon: Icons.search_rounded,
            active: false,
            quiet: true,
            onTap: onSearch,
          ),
          _RailItem(
            label: '通知',
            icon: Icons.notifications_none_rounded,
            active: false,
            quiet: true,
            badge: unread,
            onTap: onNotifications,
          ),
          _RailItem(
            label: '新建任务',
            icon: Icons.add_rounded,
            active: false,
            quiet: true,
            onTap: onNew,
          ),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.x4,
              Space.x3,
              Space.x4,
              Space.x4,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 22,
                      height: 22,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: c.line,
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        (state.username ?? '?').substring(0, 1).toUpperCase(),
                        style: Type.tiny(
                          c,
                        ).copyWith(color: c.ink2, fontWeight: FontWeight.w600),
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
                // 版本号放账户下方而不是卡片里：它不属于「我是谁」，
                // 而是「这台机器上跑的是哪一版」，报问题时用户能直接截图。
                Padding(
                  padding: const EdgeInsets.only(left: 30, top: 2),
                  child: ClientVersionLabel(version: state.clientVersion),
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
    this.badge = 0,
  });

  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;
  final bool quiet;

  /// 未读数。0 表示不显示。
  final int badge;

  @override
  State<_RailItem> createState() => _RailItemState();
}

class _RailItemState extends State<_RailItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final fg = widget.active
        ? c.ink
        : widget.quiet
        ? c.ink3
        : c.ink2;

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
              if (widget.badge > 0) ...[
                const Spacer(),
                // 未读数放右端而不是图标右上角：导航轨一行很长，
                // 贴在图标的角标会离文字太近，反而不好读。
                Container(
                  constraints: const BoxConstraints(minWidth: 16),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: c.accent,
                    borderRadius: BorderRadius.circular(Radii.full),
                  ),
                  child: Text(
                    widget.badge > 99 ? '99+' : '${widget.badge}',
                    textAlign: TextAlign.center,
                    style: Type.tiny(c).copyWith(
                      color: c.paper,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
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
  const _BottomItem({
    required this.label,
    required this.icon,
    required this.active,
  });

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
        Text(label, style: Type.tiny(c).copyWith(color: fg, fontSize: 10.5)),
      ],
    );
  }
}
