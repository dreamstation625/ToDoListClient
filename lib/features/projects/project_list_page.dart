import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/refresh_feedback.dart';
import '../../app/toast.dart';
import '../../data/api.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/refresh_button.dart';
import '../../design/tokens.dart';
import '../connect/connect_page.dart' show GhostButton;
import 'project_detail_page.dart';
import 'project_widgets.dart';

/// 项目树页（压栈页）。
///
/// 「项目」标签页默认展示「全部任务」；项目树、新建项目、改名删项目这些
/// 管理动作都在这一页，从全部任务页头部的「项目」入口进来。保留它而不是
/// 把项目列表和任务列表揉在一页里：管理项目是低频动作，不该占着默认
/// 视图的主位；但它也不能被藏没，否则新建、重命名、删除都没入口。
class ProjectListPage extends StatefulWidget {
  const ProjectListPage({super.key, required this.state, required this.toast});

  final AppState state;
  final ToastCenter toast;

  static Future<void> open(
    BuildContext context,
    AppState state,
    ToastCenter toast,
  ) {
    return Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: Motion.page,
        reverseTransitionDuration: Motion.page,
        pageBuilder: (_, __, ___) => ProjectListPage(state: state, toast: toast),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(
          opacity: anim,
          child: child,
        ),
      ),
    );
  }

  @override
  State<ProjectListPage> createState() => _ProjectListPageState();
}

class _ProjectListPageState extends State<ProjectListPage> {
  List<Project> _projects = const [];
  bool _loading = true;
  bool _refreshing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<String?> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      // 项目树走缓存回退：断网时仍能浏览上次同步的项目结构。
      final list = await widget.state.cached<List<Project>>(
        key: 'projects',
        fetch: () async {
          final raw = await widget.state.api.projectsRaw();
          return (value: Api.projectsFrom(raw), snapshot: raw);
        },
        decode: (json) => Api.projectsFrom((json as Map).cast<String, dynamic>()),
      );
      if (!mounted) return null;
      setState(() {
        _projects = list;
        _loading = false;
        _error = null;
      });
      return null;
    } catch (e) {
      if (!mounted) return null;
      final msg = e.toString();
      if (silent && _projects.isNotEmpty) {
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

  Future<void> _createProject() async {
    final name = await _promptName();
    if (name == null || name.isEmpty) return;
    try {
      await widget.state.api.createProject(name);
      await _load();
      widget.state.bumpRevision();
      if (mounted) widget.toast.success('已创建项目');
    } catch (e) {
      if (mounted) widget.toast.error(e.toString());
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

  Future<void> _open(Project project) async {
    await ProjectDetailPage.open(context, widget.state, widget.toast, project);
    // 详情里可能改名、删除，回来要刷新项目树。
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final width = MediaQuery.sizeOf(context).width;
    final pad = width >= 1200 ? Space.x9 : (width >= 700 ? Space.x6 : Space.x4);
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(right: Space.x2),
                        child: ProjectBackButton(
                          onTap: () => Navigator.of(context).maybePop(),
                        ),
                      ),
                      Text('项目', style: Type.label(c)),
                    ],
                  ),
                  const SizedBox(height: Space.x2),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(child: Text('项目', style: Type.displayMedium(c))),
                      RefreshButton(
                        onPressed: _manualRefresh,
                        busy: _refreshing,
                        height: 40,
                      ),
                      const SizedBox(width: Space.x2),
                      GhostButton(
                        label: '新建项目',
                        icon: Icons.add_rounded,
                        onTap: _createProject,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(child: _body(c, pad, bottomInset)),
          ],
        ),
      ),
    );
  }

  Widget _body(AppColors c, double pad, double bottomInset) {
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
            GhostButton(label: '重试', onTap: () => _load()),
          ],
        ),
      );
    }
    final flat = _flattenWithDepth(_projects);
    return RefreshIndicator(
      onRefresh: () => _load(silent: true),
      color: c.ink,
      backgroundColor: c.surface,
      child: ListView(
        padding: EdgeInsets.fromLTRB(pad, Space.x5, pad, bottomInset),
        children: [
          if (flat.isEmpty)
            Text('还没有项目。任务默认放在收件箱。', style: Type.bodyDim(c))
          else
            for (final entry in flat)
              _ProjectTile(
                project: entry.project,
                depth: entry.depth,
                taskHint: entry.project.isInbox ? '快速记下，稍后整理' : null,
                onTap: () => _open(entry.project),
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

/// 项目条目。缩进表达层级，不用展开箭头——这一页是「选一个进去」。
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
