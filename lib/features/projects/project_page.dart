import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/home_shell.dart';
import '../../app/toast.dart';
import '../../data/api.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';
import '../connect/connect_page.dart' show GhostButton;
import 'project_detail_page.dart';

/// 项目列表页。
///
/// 只负责一件事：把项目树列出来，点某个项目就压栈进详情。
/// 选中态不放在这里——那是详情页的事。原来这一页自己维护 `projectId`
/// 在两个分支之间切换，代价是它必须同时实现「进入」和「返回」，
/// 而现在返回归 Navigator：pop 自带动画，系统返回键和路由栈天然一致。
class ProjectPage extends StatefulWidget {
  const ProjectPage({super.key, required this.state, required this.toast});

  final AppState state;
  final ToastCenter toast;

  @override
  State<ProjectPage> createState() => _ProjectPageState();
}

class _ProjectPageState extends State<ProjectPage>
    with AutomaticKeepAliveClientMixin {
  List<Project> _projects = const [];
  bool _loadingProjects = true;
  String? _projectsError;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _loadProjects();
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
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _projectsError = e.toString();
        _loadingProjects = false;
      });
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

    if (_loadingProjects) {
      return Padding(
        padding: EdgeInsets.all(pad),
        child: Align(
          alignment: Alignment.topLeft,
          child: Text('载入中', style: Type.label(c)),
        ),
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
              GhostButton(
                label: '新建项目',
                icon: Icons.add_rounded,
                onTap: _createProject,
              ),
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
                onTap: () => ProjectDetailPage.open(
                  context,
                  widget.state,
                  widget.toast,
                  entry.project,
                ),
              ),
        ],
      ),
    );
  }

  static List<({Project project, int depth})> _flattenWithDepth(
      List<Project> nodes) {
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
                  widget.project.isInbox
                      ? Icons.inbox_outlined
                      : Icons.folder_outlined,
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
                  child: Icon(Icons.chevron_right_rounded,
                      size: 18, color: c.ink4),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 返回按钮。详情页头部用。
///
/// 32×32 的点击区对鼠标偏小，但视觉上要贴合「‹ 项目」这行的节奏，
/// 所以外面用 Padding 而不是把按钮本身撑大——撑大会把标题挤下去。
class ProjectBackButton extends StatefulWidget {
  const ProjectBackButton({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  State<ProjectBackButton> createState() => _BackButtonState();
}

class _BackButtonState extends State<ProjectBackButton> {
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

class ProjectFilterChip extends StatelessWidget {
  const ProjectFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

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

class SortMenu extends StatelessWidget {
  const SortMenu({
    super.key,
    required this.value,
    required this.descending,
    required this.onChange,
  });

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
    final current =
        _fields.firstWhere((f) => f.$1 == value, orElse: () => _fields.first);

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
              descending
                  ? Icons.arrow_downward_rounded
                  : Icons.arrow_upward_rounded,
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
class ViewToggle extends StatelessWidget {
  const ViewToggle({
    super.key,
    required this.gantt,
    required this.onToggle,
  });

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
        padding: EdgeInsets.symmetric(horizontal: Space.x3, vertical: Space.x1),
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
            Text(gantt ? '列表' : '甘特',
                style: Type.tiny(c).copyWith(color: c.ink2)),
          ],
        ),
      ),
    );
  }
}
