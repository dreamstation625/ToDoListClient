import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/refresh_feedback.dart';
import '../../app/revision_refresh.dart';
import '../../app/toast.dart';
import '../connect/connect_page.dart' show GhostButton;
import '../../data/api_client.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/refresh_button.dart';
import '../../design/tokens.dart';
import '../gantt/gantt_view.dart';
import '../tasks/quick_add.dart';
import '../tasks/task_detail.dart';
import '../tasks/task_row.dart';
import 'project_widgets.dart';

/// 项目详情页（压栈路由）。
///
/// 为什么独立成页而不是列表页里的一个分支：这条页面有「点进去、再出来」
/// 的层级关系，压栈才是对的模型。就地切换分支的写法必须自己维护
/// `projectId`、自己画返回按钮、自己接系统返回键和 Esc，任何一处漏了
/// 用户就被困在这一层——之前宽屏隐藏返回按钮就是这么把人困住的。
///
/// 压栈之后这几件事全归 Navigator 管：`pop` 自带返回动画，
/// 系统返回键和路由栈一致，Android 上按返回不会退掉整个应用。
class ProjectDetailPage extends StatelessWidget {
  const ProjectDetailPage({
    super.key,
    required this.state,
    required this.toast,
    required this.project,
  });

  final AppState state;
  final ToastCenter toast;
  final Project project;

  /// 打开某个项目。
  ///
  /// 用全屏 `PageRouteBuilder` 而不是 `MaterialPageRoute`：本项目不用
  /// Material 的默认转场（那套带阴影和大幅横移），与整体克制的风格不符。
  /// 这里只做一段短淡入，和弹层的观感统一。
  static Future<void> open(
    BuildContext context,
    AppState state,
    ToastCenter toast,
    Project project,
  ) {
    return Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: Motion.page,
        reverseTransitionDuration: Motion.page,
        pageBuilder: (_, __, ___) => ProjectDetailPage(
          state: state,
          toast: toast,
          project: project,
        ),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(
          opacity: anim,
          child: child,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _ProjectDetailBody(state: state, toast: toast, project: project);
  }
}

class _ProjectDetailBody extends StatefulWidget {
  const _ProjectDetailBody({
    required this.state,
    required this.toast,
    required this.project,
  });

  final AppState state;
  final ToastCenter toast;
  final Project project;

  @override
  State<_ProjectDetailBody> createState() => _ProjectDetailBodyState();
}

class _ProjectDetailBodyState extends State<_ProjectDetailBody>
    with RevisionRefresh<_ProjectDetailBody> {
  List<Task> _tasks = const [];
  bool _loadingTasks = true;
  bool _refreshing = false;
  bool _showGantt = false;
  bool _loadingMore = false;
  String? _nextCursor;
  String? _tasksError;
  String? _pendingId;

  final Set<TaskStatus> _statusFilter = {};
  String _sort = '';
  bool _descending = false;

  @override
  AppState get appState => widget.state;

  @override
  void initState() {
    super.initState();
    _loadTasks();
  }

  /// 其他页面写入后静默重取项目内任务。
  @override
  void onRevisionChanged() {
    _loadTasks(silent: true);
  }

  Future<String?> _loadTasks({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loadingTasks = true;
        _tasksError = null;
      });
    }
    try {
      // 项目内任务列表同样走缓存回退：断网时点进项目仍能看到上次的任务。
      // 缓存键带上筛选与排序：换筛选条件后命中的是另一组结果，
      // 不区分键会把上一组结果当成新条件下的缓存。
      final key = 'project:${widget.project.id}:'
          '${_statusFilter.map((s) => s.wire).join(',')}:'
          '$_sort:$_descending';
      final page = await widget.state.cached<TaskListPage>(
        key: key,
        fetch: () async {
          final raw = await widget.state.api.tasksRaw(
            projectId: widget.project.id,
            includeSubprojects: true,
            status: _statusFilter.toList(),
            sort: _sort.isEmpty ? null : _sort,
            descending: _descending,
            limit: 200,
          );
          return (value: TaskListPage.fromJson(raw), snapshot: raw);
        },
        decode: (json) =>
            TaskListPage.fromJson((json as Map).cast<String, dynamic>()),
      );
      if (!mounted) return null;
      setState(() {
        _tasks = page.items;
        _nextCursor = page.nextCursor;
        _loadingTasks = false;
        _tasksError = null;
      });
      return null;
    } catch (e) {
      if (!mounted) return null;
      final msg = e.toString();
      if (silent && _tasks.isNotEmpty) {
        setState(() => _loadingTasks = false);
      } else {
        setState(() {
          _tasksError = msg;
          _nextCursor = null;
          _loadingTasks = false;
        });
      }
      return msg;
    }
  }

  /// 手动刷新按钮：转圈 + 结果提示。
  Future<void> _manualRefresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    final error = await _loadTasks(silent: true);
    if (!mounted) return;
    setState(() => _refreshing = false);
    showRefreshResult(widget.state, widget.toast, error);
  }

  /// 加载下一页。首屏走缓存回退，翻页必须联网。
  Future<void> _loadMore() async {
    final cursor = _nextCursor;
    if (cursor == null || cursor.isEmpty || _loadingMore) return;
    setState(() => _loadingMore = true);
    try {
      final raw = await widget.state.api.tasksRaw(
        projectId: widget.project.id,
        includeSubprojects: true,
        status: _statusFilter.toList(),
        sort: _sort.isEmpty ? null : _sort,
        descending: _descending,
        limit: 200,
        cursor: cursor,
      );
      if (!mounted) return;
      final page = TaskListPage.fromJson(raw);
      final seen = _tasks.map((t) => t.id).toSet();
      setState(() {
        _tasks = [
          ..._tasks,
          ...page.items.where((t) => !seen.contains(t.id)),
        ];
        _nextCursor = page.nextCursor;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      widget.toast.error(e.toString());
    }
  }

  Future<void> _toggle(Task task) async {
    if (_pendingId != null) return;
    setState(() => _pendingId = task.id);
    try {
      final next = task.status == TaskStatus.completed
          ? await widget.state.api.reopen(task.id)
          : await widget.state.api.complete(task.id);
      bumpOwn(remindersChanged: true);
      if (!mounted) return;
      setState(() {
        _tasks = _tasks.map((t) => t.id == task.id ? next : t).toList();
        _pendingId = null;
      });
      if (next.status == TaskStatus.completed) widget.toast.success('已完成');
    } catch (e) {
      if (!mounted) return;
      setState(() => _pendingId = null);
      widget.toast.error(e.toString());
    }
  }

  Future<void> _start(Task task) async {
    if (_pendingId != null) return;
    setState(() => _pendingId = task.id);
    try {
      final next = await widget.state.api.start(task.id);
      if (!mounted) return;
      setState(() {
        _tasks = _tasks.map((t) => t.id == task.id ? next : t).toList();
        _pendingId = null;
      });
      bumpOwn();
    } catch (e) {
      if (!mounted) return;
      setState(() => _pendingId = null);
      widget.toast.error(e.toString());
    }
  }

  Future<void> _pickToday(Task task) async {
    try {
      await widget.state.api.pickToday(task.id);
      bumpOwn();
      if (mounted) widget.toast.success('已加入今天');
    } catch (e) {
      if (mounted) widget.toast.error(e.toString());
    }
  }

  Future<void> _newTaskIn(BuildContext context) async {
    // 新建成功会 bumpRevision，本页通过 RevisionRefresh 静默重取。
    await QuickAddSheet.show(context, widget.state, widget.toast,
        projectId: widget.project.id);
  }

  Future<void> _rename() async {
    final name = await _promptName(
      title: '重命名项目',
      initial: widget.project.name,
    );
    if (name == null || name.trim().isEmpty) return;
    try {
      await widget.state.api.renameProject(
        widget.project.id,
        name: name.trim(),
        version: widget.project.version,
      );
      bumpOwn();
      if (!mounted) return;
      widget.toast.success('已重命名');
      // 项目对象是上一页传进来的快照，改名后本页标题还是旧名，
      // 退回去让列表重新拉。
      Navigator.of(context).maybePop();
    } catch (e) {
      if (!mounted) return;
      widget.toast.error(e.toString());
    }
  }

  Future<void> _deleteProject() async {
    final c = AppTheme.of(context).colors;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: c.surface,
        title: Text('删除这个项目？', style: Type.title(c)),
        content: Text(
          '项目必须为空才能删除。删除后进入回收站，30 天内可恢复。',
          style: Type.small(c),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text('取消', style: Type.small(c)),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text('删除', style: Type.small(c).copyWith(color: c.danger)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.state.api.deleteProject(
        widget.project.id,
        version: widget.project.version,
      );
      bumpOwn();
      if (!mounted) return;
      widget.toast.success('已删除项目');
      Navigator.of(context).maybePop();
    } on ApiException catch (e) {
      if (!mounted) return;
      // project.not_empty 的 message 已带「还有 N 个任务和 M 个子项目」，
      // 直接展示即可，不另拼文案。
      widget.toast.error(e.message);
    } catch (e) {
      if (!mounted) return;
      widget.toast.error(e.toString());
    }
  }

  Future<String?> _promptName({
    required String title,
    required String initial,
  }) {
    final c = AppTheme.of(context).colors;
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: c.surface,
        title: Text(title, style: Type.title(c)),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: Type.body(c),
          decoration: InputDecoration(
            hintText: '项目名',
            hintStyle: Type.body(c).copyWith(color: c.ink4),
            enabledBorder:
                UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
            focusedBorder:
                UnderlineInputBorder(borderSide: BorderSide(color: c.ink)),
          ),
          onSubmitted: (v) => Navigator.of(context).pop(v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text('取消', style: Type.small(c)),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: Text('保存', style: Type.small(c).copyWith(color: c.ink)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final width = MediaQuery.sizeOf(context).width;
    final pad = width >= 1200 ? Space.x9 : (width >= 700 ? Space.x6 : Space.x4);
    // 这一页是压栈页，盖住了主框架的底部导航，所以底部不用再让出
    // 导航高度——只需系统手势区和一点余量。沿用 kBottomInset 会多留
    // 一条 56px 的空白。
    final bottomInset = MediaQuery.of(context).padding.bottom + Space.x6;

    return Scaffold(
      backgroundColor: c.paper,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(pad, Space.x6, pad, 0),
              child: _header(c),
            ),
            Expanded(
              child: _showGantt
                  ? Padding(
                      padding: EdgeInsets.only(top: Space.x2),
                      child: GanttView(
                        state: widget.state,
                        toast: widget.toast,
                        projectId: widget.project.id,
                      ),
                    )
                  : _taskArea(c, pad, bottomInset),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(AppColors c) {
    final name = widget.project.name;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 返回按钮和「项目」小标签同一行，而不是让它居中于整块头部。
        // 居中会让 32px 的按钮浮在标题与筛选行之间，看起来像悬空的图标。
        Row(
          children: [
            Padding(
              padding: const EdgeInsets.only(right: Space.x2),
              child: ProjectBackButton(
                onTap: () => Navigator.of(context).maybePop(),
              ),
            ),
            Text(
              widget.project.isInbox ? '系统项目' : '项目',
              style: Type.label(c),
            ),
          ],
        ),
        const SizedBox(height: Space.x2),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(child: Text(name, style: Type.displayMedium(c))),
            if (!widget.project.isInbox) ...[
              GhostButton(
                label: '重命名',
                onTap: _rename,
              ),
              const SizedBox(width: Space.x2),
              GhostButton(
                label: '删除',
                danger: true,
                onTap: _deleteProject,
              ),
              const SizedBox(width: Space.x2),
            ],
            RefreshButton(
              onPressed: _manualRefresh,
              busy: _refreshing,
              height: 40,
            ),
            const SizedBox(width: Space.x2),
            GhostButton(
              label: '+ 新建',
              onTap: () => _newTaskIn(context),
            ),
          ],
        ),
        const SizedBox(height: Space.x5),
        Row(
          children: [
            Expanded(child: _filterBar(c)),
            ViewToggle(
              gantt: _showGantt,
              onToggle: () => setState(() => _showGantt = !_showGantt),
            ),
          ],
        ),
      ],
    );
  }

  Widget _taskArea(AppColors c, double pad, double bottomInset) {
    if (_loadingTasks) {
      return Padding(
        padding: EdgeInsets.all(pad),
        child: Align(
          alignment: Alignment.topLeft,
          child: Text('载入中', style: Type.label(c)),
        ),
      );
    }
    if (_tasksError != null) {
      return Padding(
        padding: EdgeInsets.all(pad),
        child: Text(_tasksError!, style: Type.body(c).copyWith(color: c.danger)),
      );
    }
    if (_tasks.isEmpty) {
      return Padding(
        padding: EdgeInsets.fromLTRB(pad, Space.x8, pad, pad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(width: Space.x8, height: 1, color: c.ink4),
            const SizedBox(height: Space.x4),
            Text('这里还没有任务',
                style: Type.displaySmall(c).copyWith(color: c.ink2)),
            const SizedBox(height: Space.x2),
            Text('新建的任务会落在这个项目。', style: Type.bodyDim(c)),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: () => _loadTasks(silent: true),
      color: c.ink,
      backgroundColor: c.surface,
      child: ListView.builder(
        padding: EdgeInsets.fromLTRB(
            pad - Space.x2, Space.x1, pad - Space.x2, bottomInset),
        itemCount: _tasks.length + (_nextCursor != null ? 1 : 0),
        itemBuilder: (_, i) {
          if (i == _tasks.length) {
            return Padding(
              padding: const EdgeInsets.only(top: Space.x3),
              child: Center(
                child: GhostButton(
                  label: _loadingMore ? '加载中…' : '加载更多',
                  enabled: !_loadingMore,
                  onTap: _loadMore,
                ),
              ),
            );
          }
          final task = _tasks[i];
          return TaskRow(
            key: ValueKey(task.id),
            task: task,
            busy: _pendingId == task.id,
            showSchedule: true,
            onOpen: () async {
              await TaskDetailPage.show(
                context,
                widget.state,
                widget.toast,
                task.id,
              );
              // 详情里的保存、完成、删除会 bumpRevision，本页自动刷新。
            },
            onToggle: () => _toggle(task),
            onStart: () => _start(task),
            onPickToday: () => _pickToday(task),
          );
        },
      ),
    );
  }

  Widget _filterBar(AppColors c) {
    return Wrap(
      spacing: Space.x2,
      runSpacing: Space.x2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        TaskStatusChips(
          selected: _statusFilter,
          onChanged: (next) {
            setState(() {
              _statusFilter
                ..clear()
                ..addAll(next);
            });
            _loadTasks();
          },
        ),
        const SizedBox(width: Space.x2),
        SortMenu(
          value: _sort,
          descending: _descending,
          onChange: (sort, desc) {
            setState(() {
              _sort = sort;
              _descending = desc;
            });
            _loadTasks();
          },
        ),
      ],
    );
  }
}
