import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/toast.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';
import '../connect/connect_page.dart';

/// 快速新建。
///
/// 只问一件事：要做什么。项目归属给一个可改的默认值，其余字段全部
/// 留给详情页——新建时被迫填一堆字段是这类工具最常见的摩擦来源。
///
/// 宽屏弹出居中浮层，窄屏用底部抽屉：手机上从底部出现更靠近拇指。
class QuickAddSheet extends StatefulWidget {
  const QuickAddSheet({
    super.key,
    required this.state,
    required this.toast,
    this.initialProjectId,
    this.pickToday = false,
  });

  final AppState state;
  final ToastCenter toast;
  final String? initialProjectId;

  /// 新建后顺手把任务加入「我的一天」。
  ///
  /// 在「我的一天」页新建时打开：用户是在这一页敲下的标题，
  /// 预期它出现在今天——只落进项目里还得再去挑一次，等于没完成
  /// 这次操作。Web 版也是这个行为（MyDayView.onCreated）。
  final bool pickToday;

  static Future<void> show(
    BuildContext context,
    AppState state,
    ToastCenter toast, {
    String? projectId,
    bool pickToday = false,
  }) {
    final wide = MediaQuery.sizeOf(context).width >= 720;
    if (wide) {
      return showDialog<void>(
        context: context,
        barrierColor: AppTheme.of(context).colors.scrim,
        builder: (_) => Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          insetPadding: const EdgeInsets.all(Space.x6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: QuickAddSheet(
              state: state,
              toast: toast,
              initialProjectId: projectId,
              pickToday: pickToday,
            ),
          ),
        ),
      );
    }
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: QuickAddSheet(
          state: state,
          toast: toast,
          initialProjectId: projectId,
          pickToday: pickToday,
        ),
      ),
    );
  }

  @override
  State<QuickAddSheet> createState() => _QuickAddSheetState();
}

class _QuickAddSheetState extends State<QuickAddSheet> {
  final _title = TextEditingController();
  final _focus = FocusNode();
  bool _saving = false;
  List<Project> _projects = const [];
  String? _projectId;

  @override
  void initState() {
    super.initState();
    _projectId = widget.initialProjectId;
    _loadProjects();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _title.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _loadProjects() async {
    try {
      final list = await widget.state.api.projects();
      if (!mounted) return;
      setState(() {
        _projects = _flatten(list);
        _projectId ??= _inboxId(list);
      });
    } catch (_) {
      // 项目列表拿不到不该挡住新建：任务可以先进收件箱。
    }
  }

  Future<void> _save() async {
    final text = _title.text.trim();
    if (text.isEmpty || _saving) return;
    setState(() => _saving = true);
    try {
      final created = await widget.state.api.createTask(
        title: text,
        projectId: _projectId,
      );
      if (widget.pickToday) {
        try {
          await widget.state.api.pickToday(created.id);
        } catch (_) {
          // 任务已经建好了，pick 失败不该把整次新建判成失败——
          // 重新打开「我的一天」还能看到它在项目里。
        }
      }
      widget.state.bumpRevision();
      if (!mounted) return;
      widget.toast.success('已加入');
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      widget.toast.error(e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final wide = MediaQuery.sizeOf(context).width >= 720;

    final body = Container(
      decoration: BoxDecoration(
        color: c.surface,
        border: wide ? Border.all(color: c.line) : null,
        borderRadius: wide
            ? BorderRadius.circular(Radii.md)
            : const BorderRadius.vertical(top: Radius.circular(Radii.md)),
      ),
      padding: const EdgeInsets.fromLTRB(Space.x5, Space.x4, Space.x5, Space.x4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('新建任务', style: Type.label(c)),
              const Spacer(),
              IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: Icon(Icons.close_rounded, size: 18, color: c.ink3),
                splashRadius: 18,
                tooltip: '关闭',
              ),
            ],
          ),
          const SizedBox(height: Space.x1),
          TextField(
            controller: _title,
            focusNode: _focus,
            style: Type.displaySmall(c),
            maxLines: null,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _save(),
            decoration: InputDecoration(
              hintText: '要做什么？',
              hintStyle: Type.displaySmall(c).copyWith(color: c.ink4),
              border: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
              enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
              focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.ink)),
              contentPadding: const EdgeInsets.symmetric(vertical: Space.x3),
              isDense: true,
            ),
          ),
          const SizedBox(height: Space.x4),
          Row(
            children: [
              Icon(Icons.folder_outlined, size: 14, color: c.ink4),
              const SizedBox(width: Space.x2),
              Expanded(
                child: _ProjectPicker(
                  projects: _projects,
                  value: _projectId,
                  onChanged: (v) => setState(() => _projectId = v),
                ),
              ),
              const SizedBox(width: Space.x3),
              // 按钮可用态跟着输入走。用 ValueListenableBuilder 只重建
              // 这一小块，避免每敲一个字都重建整个浮层（会打断输入法联想）。
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _title,
                builder: (_, value, __) => PrimaryButton(
                  label: _saving ? '保存中' : '保存',
                  busy: _saving,
                  enabled: value.text.trim().isNotEmpty,
                  onTap: _save,
                ),
              ),
            ],
          ),
          if (!wide) SizedBox(height: MediaQuery.paddingOf(context).bottom),
        ],
      ),
    );

    return wide ? Material(color: Colors.transparent, child: body) : SafeArea(top: false, child: body);
  }

  static List<Project> _flatten(List<Project> nodes) {
    final out = <Project>[];
    void walk(List<Project> list, int depth) {
      for (final p in list) {
        out.add(p);
        if (p.children.isNotEmpty) walk(p.children, depth + 1);
      }
    }

    walk(nodes, 0);
    return out;
  }

  static String? _inboxId(List<Project> nodes) {
    for (final p in _flatten(nodes)) {
      if (p.isInbox) return p.id;
    }
    return _flatten(nodes).isEmpty ? null : _flatten(nodes).first.id;
  }
}

/// 项目选择器。用下拉而不是自绘树：这里只需要选一个目标，
/// 项目树的价值在侧栏，不在这个一次性选择里。
class _ProjectPicker extends StatelessWidget {
  const _ProjectPicker({required this.projects, required this.value, required this.onChanged});

  final List<Project> projects;
  final String? value;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    if (projects.isEmpty) {
      return Text('收件箱', style: Type.small(c));
    }
    return DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        value: projects.any((p) => p.id == value) ? value : projects.first.id,
        isDense: true,
        isExpanded: true,
        borderRadius: BorderRadius.circular(Radii.sm),
        icon: Icon(Icons.expand_more_rounded, size: 16, color: c.ink4),
        style: Type.small(c).copyWith(color: c.ink2),
        dropdownColor: c.surface,
        items: projects
            .map(
              (p) => DropdownMenuItem(
                value: p.id,
                child: Text(p.name, style: Type.small(c).copyWith(color: c.ink2)),
              ),
            )
            .toList(),
        onChanged: onChanged,
      ),
    );
  }
}
