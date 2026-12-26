import 'package:flutter/material.dart';

import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';

/// 返回按钮。详情页、项目列表页头部用。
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

/// 状态多选条：第一个胶囊是「全部」，默认选中。
///
/// 之前 4 个状态胶囊都不选时其实也是全部，但界面上看不出来——用户
/// 会以为筛选「没生效」。把「全部」做成显式选项，选中它就是清空状态集，
/// 语义和肉眼看到的一致。
class TaskStatusChips extends StatelessWidget {
  const TaskStatusChips({
    super.key,
    required this.selected,
    required this.onChanged,
  });

  final Set<TaskStatus> selected;
  final ValueChanged<Set<TaskStatus>> onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: Space.x2,
      runSpacing: Space.x2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ProjectFilterChip(
          label: '全部',
          selected: selected.isEmpty,
          onTap: () => onChanged(<TaskStatus>{}),
        ),
        for (final s in TaskStatus.values)
          ProjectFilterChip(
            label: s.label,
            selected: selected.contains(s),
            onTap: () {
              final next = <TaskStatus>{...selected};
              if (!next.remove(s)) next.add(s);
              onChanged(next);
            },
          ),
      ],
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
