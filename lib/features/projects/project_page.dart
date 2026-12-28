import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/home_shell.dart';
import '../../app/toast.dart';
import '../../data/api.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';
import '../connect/connect_page.dart' show GhostButton;
import '../tasks/quick_add.dart';
import '../tasks/task_detail.dart';
import '../tasks/task_row.dart';
import 'project_list_page.dart';
import 'project_widgets.dart';

/// 「项目」标签页。
///
/// 与 Web 工作台对齐：默认落在「全部任务」——跨项目、含已完成/已取消，
/// 按未完成与已结束分组；每条任务行带所属项目名。之前这一页只列项目
/// 文件夹，用户要看全部任务得逐个点进项目，也没有一个「所有任务」的总览。
///
/// 项目树（新建 / 重命名 / 删除 / 逐项目查看）通过头部「项目」按钮压栈
/// 进入 [ProjectListPage]：低频的管理动作不占默认视图的主位，但入口保留。
class ProjectPage extends StatefulWidget {
  const ProjectPage({super.key, required this.state, required this.toast});

  final AppState state;
  final ToastCenter toast;

  @override
  State<ProjectPage> createState() => _ProjectPageState();
}

class _ProjectPageState extends State<ProjectPage>
    with AutomaticKeepAliveClientMixin {
  static const _pageSize = 100;

  Map<String, String> _projectNames = const {};

  List<Task> _tasks = const [];
  int _total = 0;
  String? _nextCursor;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  String? _pendingId;

  final Set<TaskStatus> _statusFilter = {};
  String _sort = '';
  bool _descending = false;

  /// 请求代号：快速切换筛选时只认最后一次请求，避免旧响应覆盖新结果。
  int _requestSeq = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _loadProjects();
    _loadTasks();
  }

  Future<void> _loadProjects() async {
    try {
      final list = await widget.state.cached<List<Project>>(
        key: 'projects',
        fetch: () async {
          final raw = await widget.state.api.projectsRaw();
          return (value: Api.projectsFrom(raw), snapshot: raw);
        },
        decode: (json) => Api.projectsFrom((json as Map).cast<String, dynamic>()),
      );
      if (!mounted) return;
      setState(() {
        _projectNames = _flattenNames(list);
      });
    } catch (_) {
      // 项目名拉不到只影响行上的项目标签，不该把任务列表也打成错误页。
    }
  }

  static Map<String, String> _flattenNames(List<Project> nodes) {
    final out = <String, String>{};
    void walk(List<Project> list) {
      for (final p in list) {
        out[p.id] = p.name;
        walk(p.children);
      }
    }

    walk(nodes);
    return out;
  }

  String _filterKey() =>
      '${_statusFilter.map((s) => s.wire).join(',')}:$_sort:$_descending';

  Future<void> _loadTasks() async {
    final seq = ++_requestSeq;
    setState(() {
      _loading = true;
      _error = null;
      _loadingMore = false;
    });
    try {
      final key = 'all_tasks:${_filterKey()}';
      final page = await widget.state.cached<TaskListPage>(
        key: key,
        fetch: () async {
          final raw = await widget.state.api.tasksRaw(
            status: _statusFilter.toList(),
            sort: _sort.isEmpty ? null : _sort,
            descending: _descending,
            limit: _pageSize,
          );
          return (value: TaskListPage.fromJson(raw), snapshot: raw);
        },
        decode: (json) =>
            TaskListPage.fromJson((json as Map).cast<String, dynamic>()),
      );
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _tasks = page.items;
        _total = page.total;
        _nextCursor = page.nextCursor;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _error = e.toString();
        _loading = false;
        _tasks = const [];
        _total = 0;
        _nextCursor = null;
      });
    }
  }

  Future<void> _loadMore() async {
    final cursor = _nextCursor;
    if (cursor == null || cursor.isEmpty || _loadingMore) return;
    final seq = _requestSeq;
    setState(() => _loadingMore = true);
    try {
      final raw = await widget.state.api.tasksRaw(
        status: _statusFilter.toList(),
        sort: _sort.isEmpty ? null : _sort,
        descending: _descending,
        limit: _pageSize,
        cursor: cursor,
      );
      if (!mounted || seq != _requestSeq) return;
      final page = TaskListPage.fromJson(raw);
      final seen = _tasks.map((t) => t.id).toSet();
      setState(() {
        _tasks = [
          ..._tasks,
          ...page.items.where((t) => !seen.contains(t.id)),
        ];
        _total = page.total;
        _nextCursor = page.nextCursor;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      widget.toast.error(e.toString());
    }
  }

  /// 状态转换成功后把结果写回列表。
  ///
  /// 当前有状态筛选时，新状态若不在筛选里就把这行移出列表——否则筛选
  /// 结果里会留一条「已完成」却挂在「待开始」筛选下的矛盾行。
  void _applyTask(Task next) {
    final dropped =
        _statusFilter.isNotEmpty && !_statusFilter.contains(next.status);
    setState(() {
      if (dropped) {
        _tasks = _tasks.where((t) => t.id != next.id).toList();
        if (_total > 0) _total--;
      } else {
        _tasks = _tasks.map((t) => t.id == next.id ? next : t).toList();
      }
      _pendingId = null;
    });
  }

  Future<void> _toggle(Task task) async {
    if (_pendingId != null) return;
    setState(() => _pendingId = task.id);
    try {
      final next = task.status == TaskStatus.completed
          ? await widget.state.api.reopen(task.id)
          : await widget.state.api.complete(task.id);
      widget.state.bumpRevision(remindersChanged: true);
      if (!mounted) return;
      _applyTask(next);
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
      _applyTask(next);
      widget.state.bumpRevision();
    } catch (e) {
      if (!mounted) return;
      setState(() => _pendingId = null);
      widget.toast.error(e.toString());
    }
  }

  Future<void> _pickToday(Task task) async {
    try {
      await widget.state.api.pickToday(task.id);
      widget.state.bumpRevision();
      if (mounted) widget.toast.success('已加入今天');
    } catch (e) {
      if (mounted) widget.toast.error(e.toString());
    }
  }

  Future<void> _newTask() async {
    await QuickAddSheet.show(context, widget.state, widget.toast);
    if (mounted) await _loadTasks();
  }

  Future<void> _openProjects() async {
    await ProjectListPage.open(context, widget.state, widget.toast);
    if (!mounted) return;
    await Future.wait([_loadProjects(), _loadTasks()]);
  }

  Future<void> _openTask(Task task) async {
    await TaskDetailPage.show(context, widget.state, widget.toast, task.id);
    if (mounted) await _loadTasks();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final c = AppTheme.of(context).colors;
    final width = MediaQuery.sizeOf(context).width;
    final pad = width >= 1200 ? Space.x9 : (width >= 700 ? Space.x6 : Space.x4);
    final bottomInset = kBottomInset(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(pad, Space.x8, pad, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(child: Text('全部任务', style: Type.displayMedium(c))),
                  GhostButton(
                    label: '项目',
                    icon: Icons.folder_outlined,
                    onTap: _openProjects,
                  ),
                  const SizedBox(width: Space.x2),
                  GhostButton(
                    label: '+ 新建',
                    onTap: _newTask,
                  ),
                ],
              ),
              const SizedBox(height: Space.x5),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TaskStatusChips(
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
              ),
            ],
          ),
        ),
        Expanded(child: _taskArea(c, pad, bottomInset)),
      ],
    );
  }

  Widget _taskArea(AppColors c, double pad, double bottomInset) {
    if (_loading) {
      return Padding(
        padding: EdgeInsets.all(pad),
        child: Align(
          alignment: Alignment.topLeft,
          child: Text('载入中', style: Type.label(c)),
        ),
      );
    }
    if (_error != null) {
      return Padding(
        padding: EdgeInsets.all(pad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!, style: Type.body(c).copyWith(color: c.danger)),
            const SizedBox(height: Space.x3),
            GhostButton(label: '重试', onTap: _loadTasks),
          ],
        ),
      );
    }
    if (_tasks.isEmpty) {
      return RefreshIndicator(
        onRefresh: _loadTasks,
        color: c.ink,
        backgroundColor: c.surface,
        child: ListView(
          padding: EdgeInsets.fromLTRB(pad, Space.x8, pad, bottomInset),
          children: [
            Container(width: Space.x8, height: 1, color: c.ink4),
            const SizedBox(height: Space.x4),
            Text(
              _statusFilter.isEmpty ? '还没有任务' : '当前筛选下没有任务',
              style: Type.displaySmall(c).copyWith(color: c.ink2),
            ),
            const SizedBox(height: Space.x2),
            Text(
              _statusFilter.isEmpty ? '新建的任务会出现在这里。' : '换个状态筛选，或新建一条任务。',
              style: Type.bodyDim(c),
            ),
          ],
        ),
      );
    }

    final open = _tasks.where((t) => t.status.isOpen).toList();
    final closed = _tasks.where((t) => t.status.isClosed).toList();
    final filtered = _statusFilter.isNotEmpty;

    return RefreshIndicator(
      onRefresh: _loadTasks,
      color: c.ink,
      backgroundColor: c.surface,
      child: ListView(
        padding: EdgeInsets.fromLTRB(
            pad - Space.x2, Space.x4, pad - Space.x2, bottomInset),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.x2, 0, Space.x2, Space.x2),
            child: Text(
              filtered ? '筛出 $_total 条' : '共 $_total 条',
              style: Type.tiny(c).copyWith(color: c.ink4),
            ),
          ),
          if (open.isNotEmpty) ...[
            _GroupHeader(text: '未完成 · ${open.length}', c: c),
            for (final t in open) _row(t),
          ],
          if (closed.isNotEmpty) ...[
            if (open.isNotEmpty) const SizedBox(height: Space.x4),
            _GroupHeader(text: '已完成与已取消 · ${closed.length}', c: c),
            for (final t in closed) _row(t),
          ],
          if (_nextCursor != null)
            Padding(
              padding: const EdgeInsets.only(top: Space.x3),
              child: Center(
                child: GhostButton(
                  label: _loadingMore ? '加载中…' : '加载更多',
                  enabled: !_loadingMore,
                  onTap: _loadMore,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _row(Task t) {
    return TaskRow(
      key: ValueKey(t.id),
      task: t,
      busy: _pendingId == t.id,
      showProject: true,
      projectLabel: _projectNames[t.projectId],
      showSchedule: true,
      onOpen: () => _openTask(t),
      onToggle: () => _toggle(t),
      onStart: () => _start(t),
      onPickToday: () => _pickToday(t),
    );
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader({required this.text, required this.c});

  final String text;
  final AppColors c;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.x2, Space.x2, Space.x2, Space.x2),
      child: Text(text, style: Type.label(c)),
    );
  }
}
