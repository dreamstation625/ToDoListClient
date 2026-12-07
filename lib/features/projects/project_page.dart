import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/home_shell.dart';
import '../../app/toast.dart';
import '../../data/api.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';
import '../connect/connect_page.dart';
import '../gantt/gantt_view.dart';
import '../tasks/quick_add.dart';
import '../tasks/task_detail.dart';
import '../tasks/task_row.dart';

/// 项目页。
///
/// 两级结构：没有选中项目时是项目列表，选中后是该项目下的任务。
///
/// 两级都靠「进入 / 返回」切换，与文档第 2 节「窄屏按列表、详情和视图
/// 逐级打开」一致。**不按宽度做并排**：曾经想宽屏并排显示列表与任务，
/// 但实际只做了「宽屏隐藏返回按钮」，结果宽屏进了项目就出不来——现在
/// 统一给返回入口，列表与任务始终是两级。
class ProjectPage extends StatefulWidget {
  const ProjectPage({
    super.key,
    required this.state,
    required this.toast,
    required this.projectId,
    required this.onSelectProject,
  });

  final AppState state;
  final ToastCenter toast;
  final String? projectId;
  final ValueChanged<String?> onSelectProject;

  @override
  State<ProjectPage> createState() => _ProjectPageState();
}

class _ProjectPageState extends State<ProjectPage> with AutomaticKeepAliveClientMixin {
  List<Project> _projects = const [];
  bool _loadingProjects = true;
  String? _projectsError;

  List<Task> _tasks = const [];
  bool _loadingTasks = false;
  String? _tasksError;
  String? _pendingId;
  /// 项目内视图：列表 / 甘特。
  bool _showGantt = false;

  final Set<TaskStatus> _statusFilter = {};
  String _sort = '';
  bool _descending = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _loadProjects();
  }

  @override
  void didUpdateWidget(covariant ProjectPage old) {
    super.didUpdateWidget(old);
    if (old.projectId != widget.projectId) {
      _loadTasks();
    }
  }

  Future<void> _loadProjects() async {
    setState(() {
      _loadingProjects = true;
      _projectsError = null;
    });
    try {
      // 项目树走缓存回退：断网时仍能浏览上次同步的项目结构，
      // 否则整个「项目」标签页会变成一片错误提示。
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
        _projects = list;
        _loadingProjects = false;
      });
      if (widget.projectId != null) await _loadTasks();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _projectsError = e.toString();
        _loadingProjects = false;
      });
    }
  }

  Future<void> _loadTasks() async {
    final id = widget.projectId;
    if (id == null) return;
    setState(() {
      _loadingTasks = true;
      _tasksError = null;
    });
    try {
      final page = await widget.state.api.tasks(
        projectId: id,
        includeSubprojects: true,
        status: _statusFilter.toList(),
        sort: _sort.isEmpty ? null : _sort,
        descending: _descending,
        limit: 200,
      );
      if (!mounted) return;
      setState(() {
        _tasks = page.items;
        _loadingTasks = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _tasksError = e.toString();
        _loadingTasks = false;
      });
    }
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
      setState(() {
        _tasks = _tasks.map((t) => t.id == task.id ? next : t).toList();
        _pendingId = null;
      });
      if (next.status == TaskStatus.completed) widget.toast.show('完成');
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
      widget.state.bumpRevision();
    } catch (e) {
      if (!mounted) return;
      setState(() => _pendingId = null);
      widget.toast.error(e.toString());
    }
  }

  Future<void> _createProject() async {
    final name = await _promptName();
    if (name == null || name.isEmpty) return;
    try {
      await widget.state.api.createProject(name);
      await _loadProjects();
      widget.state.bumpRevision();
      widget.toast.show('已创建项目');
    } catch (e) {
      if (!mounted) return;
      widget.toast.error(e.toString());
    }
  }

  Future<String?> _promptName() {
    final c = AppTheme.of(context).colors;
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: c.surface,
        title: Text('新建项目', style: Type.title(c)),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: Type.body(c),
          decoration: InputDecoration(
            hintText: '项目名',
            hintStyle: Type.body(c).copyWith(color: c.ink4),
            enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
            focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.ink)),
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
            child: Text('创建', style: Type.small(c).copyWith(color: c.ink)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final c = AppTheme.of(context).colors;
    final width = MediaQuery.sizeOf(context).width;
    final pad = width >= 1200 ? Space.x9 : (width >= 700 ? Space.x6 : Space.x4);

    if (widget.projectId == null) {
      return _buildProjectList(c, pad);
    }
    return _buildProjectTasks(c, pad, width);
  }

  Widget _buildProjectList(AppColors c, double pad) {
    if (_loadingProjects) {
      return Padding(
        padding: EdgeInsets.all(pad),
        child: Align(alignment: Alignment.topLeft, child: Text('载入中', style: Type.label(c))),
      );
    }
    if (_projectsError != null) {
      return Padding(
        padding: EdgeInsets.all(pad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_projectsError!, style: Type.body(c).copyWith(color: c.danger)),
            const SizedBox(height: Space.x3),
            GhostButton(label: '重试', onTap: _loadProjects),
          ],
        ),
      );
    }

    final flat = _flattenWithDepth(_projects);

    return RefreshIndicator(
      onRefresh: _loadProjects,
      color: c.ink,
      backgroundColor: c.surface,
      child: ListView(
        padding: EdgeInsets.fromLTRB(pad, Space.x8, pad, kBottomInset(context)),
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(child: Text('项目', style: Type.displayMedium(c))),
              GhostButton(label: '新建项目', icon: Icons.add_rounded, onTap: _createProject),
            ],
          ),
          const SizedBox(height: Space.x6),
          if (flat.isEmpty)
            Text('还没有项目。任务默认放在收件箱。', style: Type.bodyDim(c))
          else
            for (final entry in flat)
              _ProjectTile(
                project: entry.project,
                depth: entry.depth,
                taskHint: entry.project.isInbox ? '快速记下，稍后整理' : null,
                onTap: () => widget.onSelectProject(entry.project.id),
              ),
        ],
      ),
    );
  }

  Widget _buildProjectTasks(AppColors c, double pad, double width) {
    final project = _findProject(_projects, widget.projectId!);
    final name = project?.name ?? '项目';

    // 甘特是项目级视图：它按 projectId 取窗口，没有「全局甘特」。
    if (_showGantt) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(pad, Space.x6, pad, 0),
            child: Row(
              children: [
                // 同列表视图：甘特是项目级视图，返回入口不能按宽度隐藏，
                // 否则宽屏进了甘特一样出不去。
                Padding(
                  padding: const EdgeInsets.only(right: Space.x2),
                  child: _BackButton(onTap: () => widget.onSelectProject(null)),
                ),
                Expanded(child: Text(name, style: Type.displayMedium(c))),
                _ViewToggle(
                  gantt: true,
                  onToggle: () => setState(() => _showGantt = false),
                ),
              ],
            ),
          ),
          const SizedBox(height: Space.x2),
          Expanded(
            child: GanttView(
              state: widget.state,
              toast: widget.toast,
              projectId: widget.projectId!,
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(pad, Space.x6, pad, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  // 返回入口在任何宽度下都要有。
                  //
                  // 这里原先是 `if (width < 1100)`，理由是「宽屏有侧栏，
                  // 这一步可以省」。那个理由不成立：宽屏的侧栏是**导航栏**
                  // （我的一天 / 项目 / 日历…），点它不会把 projectId 置回
                  // null，只是切标签。于是进入某个项目后，宽屏用户没有任何
                  // 办法退回项目列表——只能关掉重开。
                  //
                  // 进入第二级视图后，返回是这层视图自己的责任，不该赌
                  // 「外面还有别的出口」。
                  Padding(
                    padding: const EdgeInsets.only(right: Space.x2),
                    child: _BackButton(onTap: () => widget.onSelectProject(null)),
                  ),
                  Text(project?.isInbox == true ? '系统项目' : '项目', style: Type.label(c)),
                ],
              ),
              const SizedBox(height: Space.x2),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(child: Text(name, style: Type.displayMedium(c))),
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
                  _ViewToggle(
                    gantt: false,
                    onToggle: () => setState(() => _showGantt = true),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: _loadingTasks
              ? Padding(
                  padding: EdgeInsets.all(pad),
                  child: Align(alignment: Alignment.topLeft, child: Text('载入中', style: Type.label(c))),
                )
              : _tasksError != null
                  ? Padding(
                      padding: EdgeInsets.all(pad),
                      child: Text(_tasksError!, style: Type.body(c).copyWith(color: c.danger)),
                    )
                  : _tasks.isEmpty
                      ? Padding(
                          padding: EdgeInsets.fromLTRB(pad, Space.x8, pad, pad),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(width: Space.x8, height: 1, color: c.ink4),
                              const SizedBox(height: Space.x4),
                              Text('这里还没有任务', style: Type.displaySmall(c).copyWith(color: c.ink2)),
                              const SizedBox(height: Space.x2),
                              Text('新建的任务会落在这个项目。', style: Type.bodyDim(c)),
                            ],
                          ),
                        )
                      : RefreshIndicator(
                          onRefresh: _loadTasks,
                          color: c.ink,
                          backgroundColor: c.surface,
                          child: ListView.builder(
                            // 底部同 my_day：给导航栏让出空间。
                            padding: EdgeInsets.fromLTRB(pad - Space.x2, Space.x1, pad - Space.x2, kBottomInset(context)),
                            itemCount: _tasks.length,
                            itemBuilder: (_, i) {
                              final task = _tasks[i];
                              return TaskRow(
                                key: ValueKey(task.id),
                                task: task,
                                busy: _pendingId == task.id,
                                onOpen: () => TaskDetailSheet.show(
                                  context,
                                  widget.state,
                                  widget.toast,
                                  task.id,
                                ),
                                onToggle: () => _toggle(task),
                                onStart: () => _start(task),
                              );
                            },
                          ),
                        ),
        ),
      ],
    );
  }

  Widget _filterBar(AppColors c) {
    const statuses = TaskStatus.values;
    return Wrap(
      spacing: Space.x2,
      runSpacing: Space.x2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final s in statuses)
          _FilterChip(
            label: s.label,
            selected: _statusFilter.contains(s),
            onTap: () {
              setState(() {
                if (!_statusFilter.remove(s)) _statusFilter.add(s);
              });
              _loadTasks();
            },
          ),
        const SizedBox(width: Space.x2),
        _SortMenu(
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

  void _newTaskIn(BuildContext context) {
    QuickAddSheet.show(context, widget.state, widget.toast, projectId: widget.projectId);
  }

  static List<({Project project, int depth})> _flattenWithDepth(List<Project> nodes) {
    final out = <({Project project, int depth})>[];
    void walk(List<Project> list, int depth) {
      for (final p in list) {
        out.add((project: p, depth: depth));
        walk(p.children, depth + 1);
      }
    }

    walk(nodes, 0);
    return out;
  }

  static Project? _findProject(List<Project> nodes, String id) {
    for (final entry in _flattenWithDepth(nodes)) {
      if (entry.project.id == id) return entry.project;
    }
    return null;
  }
}

/// 项目条目。缩进表达层级，不用展开箭头——这一页是「选一个进去」，
/// 树形展开的操作放在侧栏。
class _ProjectTile extends StatefulWidget {
  const _ProjectTile({
    required this.project,
    required this.depth,
    required this.onTap,
    this.taskHint,
  });

  final Project project;
  final int depth;
  final VoidCallback onTap;
  final String? taskHint;

  @override
  State<_ProjectTile> createState() => _ProjectTileState();
}

class _ProjectTileState extends State<_ProjectTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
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
          padding: EdgeInsets.only(
            left: Space.x2 + widget.depth * 16,
            right: Space.x2,
            top: Space.x3,
            bottom: Space.x3,
          ),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: c.lineSoft)),
            color: _hover ? c.ink.withValues(alpha: 0.028) : Colors.transparent,
          ),
          child: Row(
            // 图标与第一行文字对齐，而不是与整个两行块居中。
            // 收件箱那行有副标题、其他行没有，居中会让图标一高一低。
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  widget.project.isInbox ? Icons.inbox_outlined : Icons.folder_outlined,
                  size: 15,
                  color: _hover ? c.ink2 : c.ink4,
                ),
              ),
              const SizedBox(width: Space.x3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.project.name,
                      style: Type.body(c).copyWith(color: c.ink, height: 1.3),
                    ),
                    if (widget.taskHint != null) ...[
                      const SizedBox(height: 1),
                      Text(widget.taskHint!, style: Type.tiny(c)),
                    ],
                  ],
                ),
              ),
              AnimatedOpacity(
                opacity: _hover ? 1 : 0,
                duration: Motion.hover,
                child: Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(Icons.chevron_right_rounded, size: 18, color: c.ink4),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BackButton extends StatefulWidget {
  const _BackButton({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_BackButton> createState() => _BackButtonState();
}

class _BackButtonState extends State<_BackButton> {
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
        child: SizedBox(
          width: 32,
          height: 32,
          child: Icon(
            Icons.chevron_left_rounded,
            size: 20,
            color: _hover ? c.ink : c.ink3,
          ),
        ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: Motion.hover,
        curve: Motion.settle,
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: Space.x3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.full),
          border: Border.all(color: selected ? c.ink : c.line),
          color: selected ? c.ink : Colors.transparent,
        ),
        child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Text(
              label,
              style: Type.tiny(c).copyWith(color: selected ? c.paper : c.ink3),
            ),
          ),
      ),
    );
  }
}

class _SortMenu extends StatelessWidget {
  const _SortMenu({required this.value, required this.descending, required this.onChange});

  final String value;
  final bool descending;
  final void Function(String sort, bool desc) onChange;

  static const _fields = [
    ('', '默认'),
    ('plannedEnd', '计划完成'),
    ('plannedStart', '计划开始'),
    ('priority', '优先级'),
    ('title', '标题'),
    ('createdAt', '创建时间'),
    ('updatedAt', '更新时间'),
  ];

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final current = _fields.firstWhere((f) => f.$1 == value, orElse: () => _fields.first);

    return PopupMenuButton<String>(
      tooltip: '排序',
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.sm),
        side: BorderSide(color: c.line),
      ),
      onSelected: (v) {
        if (v == '__order__') {
          onChange(value, !descending);
        } else {
          onChange(v, descending);
        }
      },
      itemBuilder: (_) => [
        for (final f in _fields)
          PopupMenuItem(
            value: f.$1,
            height: 36,
            child: Text(f.$2, style: Type.small(c).copyWith(color: c.ink2)),
          ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: '__order__',
          height: 36,
          child: Text(
            descending ? '改为升序' : '改为降序',
            style: Type.small(c).copyWith(color: c.ink2),
          ),
        ),
      ],
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: Space.x3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.full),
          border: Border.all(color: c.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(current.$2, style: Type.tiny(c).copyWith(color: c.ink3)),
            const SizedBox(width: Space.x1),
            Icon(
              descending ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded,
              size: 12,
              color: c.ink4,
            ),
          ],
        ),
      ),
    );
  }
}

/// 列表 / 甘特的切换。
///
/// 做成两个小胶囊而不是 TabBar：这里只有两个选项，TabBar 会带一条
/// 贯穿整行的下划线，视觉上比内容还重。
class _ViewToggle extends StatelessWidget {
  const _ViewToggle({required this.gantt, required this.onToggle});

  /// 当前是否在甘特视图。
  final bool gantt;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return GestureDetector(
      onTap: onToggle,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: Space.x3, vertical: Space.x1),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.full),
          border: Border.all(color: c.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              gantt ? Icons.view_list_outlined : Icons.view_timeline_outlined,
              size: 13,
              color: c.ink3,
            ),
            const SizedBox(width: Space.x1),
            Text(gantt ? '列表' : '甘特', style: Type.tiny(c).copyWith(color: c.ink2)),
          ],
        ),
      ),
    );
  }
}
