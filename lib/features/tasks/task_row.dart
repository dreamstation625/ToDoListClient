import 'package:flutter/material.dart';

import '../../data/datetime.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';

/// 一条任务。
///
/// 这一行的信息层级刻意做成三段：
///   1. 标题——唯一的视觉重点，允许换行；
///   2. 元信息——排期、优先级、所属项目，字号压到 11.5，颜色降一档；
///   3. 操作——默认隐形，鼠标进到这一行才出现。
///
/// 不用卡片、不用阴影、不用圆角底色。列表靠一根细分隔线组织结构，
/// 这样一屏能看到更多任务，也不会被一堆方块框住视线。
class TaskRow extends StatefulWidget {
  const TaskRow({
    super.key,
    required this.task,
    required this.onToggle,
    required this.onOpen,
    this.onStart,
    this.onDismiss,
    this.dismissTooltip = '今天不做',
    this.onPickToday,
    this.projectLabel,
    this.showProject = false,
    this.showDismiss = false,
    this.showSchedule = false,
    this.busy = false,
    this.dense = false,
  });

  final Task task;
  final VoidCallback onToggle;
  final VoidCallback onOpen;
  final VoidCallback? onStart;

  /// 「今天不做」：只压制当天的自动出现，不删任务。
  final VoidCallback? onDismiss;

  /// [onDismiss] 的提示文案。手动加入组里它表示「移出今天」。
  final String dismissTooltip;

  /// 手动加入「我的一天」。非空且 [showDismiss] 为 false 时显示为
  /// 行尾的一个入口。
  final VoidCallback? onPickToday;

  final String? projectLabel;
  final bool showProject;
  final bool showDismiss;

  /// 显示「开始」「截止」两个计划时间，未设置的一端用占位符「-」。
  ///
  /// 项目任务列表用它把排期摊开；其他列表保持只显示截止，避免
  /// 一屏里每条都多出两个时间字段。
  final bool showSchedule;

  /// 状态转换提交中。禁用勾选、整体降透明度，避免连点产生并发写。
  final bool busy;

  /// 紧凑模式：行高与间距收一档，用于宽屏三栏。
  final bool dense;

  @override
  State<TaskRow> createState() => _TaskRowState();
}

class _TaskRowState extends State<TaskRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final t = AppTheme.of(context);
    final c = t.colors;
    final task = widget.task;
    final done = task.status == TaskStatus.completed;
    final canceled = task.status == TaskStatus.canceled;

    final due = formatPlan(task.plannedEnd);
    final dueTone = _dueTone();
    final meta = _metaLine(task, due, dueTone, c);

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onOpen,
        child: AnimatedOpacity(
          // 提交中降透明度而不是禁用点击：用户仍能打开详情看内容。
          opacity: widget.busy ? 0.5 : 1,
          duration: Motion.hover,
          curve: Motion.settle,
          child: Container(
            decoration: BoxDecoration(
              color: _hover ? c.ink.withValues(alpha: 0.032) : Colors.transparent,
              borderRadius: BorderRadius.circular(Radii.sm),
            ),
            padding: EdgeInsets.symmetric(
              horizontal: Space.x2,
              vertical: widget.dense ? Space.x2 : Space.x3,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Tick(
                  done: done,
                  disabled: widget.busy || canceled,
                  onTap: widget.onToggle,
                  title: task.title,
                ),
                const SizedBox(width: Space.x3),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        task.title,
                        style: Type.body(c).copyWith(
                          color: done || canceled ? c.ink3 : c.ink,
                          decoration: done || canceled ? TextDecoration.lineThrough : null,
                          decorationColor: canceled ? c.lineStrong : c.ink4,
                          decorationThickness: 1,
                        ),
                      ),
                      if (meta != null) ...[
                        SizedBox(height: widget.dense ? 1 : 3),
                        meta,
                      ],
                    ],
                  ),
                ),
                // 尾部操作区宽度固定，避免出现/消失时标题横向跳动。
                // 触屏上两个动作常显，所以给足宽度；桌面上默认隐形，
                // 但**仍占位**——否则鼠标划过时标题会突然变窄重排。
                SizedBox(
                  width: _actionsWidth(context),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (widget.showDismiss && widget.onDismiss != null)
                        _GhostIcon(
                          // 触屏没有 hover，必须常显；桌面上鼠标进来才出现，
                          // 否则每一行都挂着叉号和箭头，界面会很吵。
                          visible: _hover || _isTouch(context),
                          icon: Icons.close_rounded,
                          tooltip: widget.dismissTooltip,
                          onTap: widget.onDismiss!,
                        )
                      else if (widget.onPickToday != null && !task.status.isClosed)
                        _GhostIcon(
                          visible: _hover || _isTouch(context),
                          icon: Icons.wb_sunny_outlined,
                          tooltip: '加入今天',
                          onTap: widget.onPickToday!,
                        ),
                      if (task.status == TaskStatus.notStarted && widget.onStart != null)
                        _GhostIcon(
                          visible: _hover || _isTouch(context),
                          icon: Icons.arrow_outward_rounded,
                          tooltip: '开始',
                          onTap: widget.onStart!,
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 元信息行。全部为空时返回 null，省掉一整行高度。
  Widget? _metaLine(Task task, String due, _DueTone tone, AppColors c) {
    final parts = <Widget>[];

    if (widget.showSchedule) {
      // 项目任务列表要把两端排期摊开；没设置的一端用占位符「-」撑住列位，
      // 否则「开始」或「截止」有时在这行、有时不在，扫一眼很难对齐。
      final s = formatSchedule(task.plannedStart);
      final e = formatSchedule(task.plannedEnd);
      parts.add(_Meta(
        c: c,
        text: '开始 $s',
        color: s == '-' ? c.ink4 : c.ink3,
      ));
      final overdue = tone == _DueTone.overdue && !task.status.isClosed;
      parts.add(_Meta(
        c: c,
        icon: overdue ? Icons.schedule_rounded : null,
        text: '截止 $e',
        color: switch (tone) {
          _DueTone.overdue => c.danger,
          _DueTone.today => c.accent,
          _DueTone.normal => e == '-' ? c.ink4 : c.ink3,
        },
        bold: tone == _DueTone.overdue,
      ));
    }
    if (task.priority >= 1) {
      parts.add(_Meta(
        c: c,
        icon: Icons.flag_outlined,
        text: priorityLabel(task.priority),
        color: c.accentInk,
      ));
    }
    if (task.status == TaskStatus.inProgress) {
      parts.add(_Meta(c: c, text: TaskStatus.inProgress.label, color: c.ok));
    }
    if (!widget.showSchedule && due.isNotEmpty) {
      parts.add(
        _Meta(
          c: c,
          icon: task.overdue ? Icons.schedule_rounded : null,
          text: due,
          color: switch (tone) {
            _DueTone.overdue => c.danger,
            _DueTone.today => c.accent,
            _DueTone.normal => c.ink3,
          },
          bold: tone == _DueTone.overdue,
        ),
      );
    }
    if (task.hasChildren) {
      parts.add(_Meta(c: c, text: '${task.doneChildCount}/${task.childCount}', color: c.ink4));
    }
    if (widget.showProject && (widget.projectLabel?.isNotEmpty ?? false)) {
      parts.add(_Meta(c: c, text: widget.projectLabel!, color: c.ink3, dot: true));
    }
    for (final label in task.labels) {
      parts.add(_Meta(c: c, text: label.name, color: c.ink3, dotColor: _parseColor(label.color, c)));
    }

    if (parts.isEmpty) return null;

    return Wrap(
      spacing: Space.x2,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: parts,
    );
  }

  /// 尾部操作的占位宽度。按实际会出现的按钮数算，不留多余空白。
  double _actionsWidth(BuildContext context) {
    var count = 0;
    if (widget.showDismiss && widget.onDismiss != null) {
      count++;
    } else if (widget.onPickToday != null && !widget.task.status.isClosed) {
      count++;
    }
    if (widget.task.status == TaskStatus.notStarted && widget.onStart != null) count++;
    if (count == 0) return 0;
    return count * 26.0;
  }

  /// 逾期优先于「今天到期」：两者同时命中时，逾期更需要被看见。
  _DueTone _dueTone() {
    final task = widget.task;
    if (task.status.isClosed) return _DueTone.normal;
    if (task.overdue) return _DueTone.overdue;
    final end = task.plannedEnd;
    if (end == null) return _DueTone.normal;
    if (end.isDate && end.date == todayIso()) return _DueTone.today;
    return _DueTone.normal;
  }

  static bool _isTouch(BuildContext context) =>
      Theme.of(context).platform == TargetPlatform.android ||
      Theme.of(context).platform == TargetPlatform.iOS;

  static Color _parseColor(String raw, AppColors c) {
    var s = raw.trim();
    if (s.startsWith('#')) s = s.substring(1);
    if (s.length == 3) {
      s = s.split('').map((ch) => '$ch$ch').join();
    }
    final v = int.tryParse(s, radix: 16);
    if (v == null) return c.ink4;
    return Color(s.length <= 6 ? 0xFF000000 | v : v);
  }
}

enum _DueTone { overdue, today, normal }

/// 勾选框。
///
/// 自己画而不是用 Checkbox：需要「按下就缩一下、完成时打个轻过冲」
/// 这两个动效，而 Material Checkbox 的动画曲线改不动。
class _Tick extends StatefulWidget {
  const _Tick({
    required this.done,
    required this.disabled,
    required this.onTap,
    required this.title,
  });

  final bool done;
  final bool disabled;
  final VoidCallback onTap;
  final String title;

  @override
  State<_Tick> createState() => _TickState();
}

class _TickState extends State<_Tick> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final scale = _pressed ? 0.86 : 1.0;

    return Semantics(
      button: true,
      checked: widget.done,
      label: widget.done ? '取消完成：${widget.title}' : '标记完成：${widget.title}',
      // 用 GestureDetector + 独立的 onTap，让手势竞技场自然判定。
      //
      // 外层 TaskRow 也是 GestureDetector（点整行开详情）。子级先加入
      // 竞技场，同一次点击会被子级赢下——这是 Flutter 的默认行为，
      // 前提是子级声明了完整的 onTap（而不是只声明 onTapDown/onTapUp）。
      // 之前只声明 down/up 时两条手势都会参与竞争，父级的 tap 会先识别。
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: widget.disabled ? null : (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.disabled
            ? null
            : () {
                setState(() => _pressed = false);
                widget.onTap();
              },
        child: SizedBox(
          // 触控热区 32×32，视觉圆环只有 16。小圆点直接当热区会点不中。
          width: 32,
          height: 32,
          child: Center(
            child: AnimatedScale(
              scale: scale,
              // 按下压到 60ms，抬起回弹用 hover 一档。按下必须即时，
              // 否则手指已经抬起、下沉和回弹撞在一起，表现为「点了没准」。
              duration: _pressed ? Motion.press : Motion.hover,
              curve: Motion.settle,
              child: AnimatedContainer(
                duration: Motion.hover,
                curve: Motion.settle,
                width: 16,
                height: 16,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: widget.done ? c.ok : Colors.transparent,
                  border: Border.all(
                    color: widget.done
                        ? c.ok
                        : _pressed
                            ? c.accent
                            : c.lineStrong,
                    width: 1.5,
                  ),
                ),
                child: AnimatedScale(
                  scale: widget.done ? 1 : 0.4,
                  duration: Motion.expand,
                  curve: Motion.spring,
                  child: AnimatedOpacity(
                    opacity: widget.done ? 1 : 0,
                    duration: Motion.hover,
                    child: Icon(Icons.check_rounded, size: 11, color: c.paper),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Meta extends StatelessWidget {
  const _Meta({
    required this.c,
    required this.text,
    required this.color,
    this.icon,
    this.dot = false,
    this.dotColor,
    this.bold = false,
  });

  final AppColors c;
  final String text;
  final Color color;
  final IconData? icon;
  final bool dot;
  final Color? dotColor;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 11, color: color),
          const SizedBox(width: 3),
        ],
        if (dot) ...[
          Text('·', style: Type.tiny(c).copyWith(color: c.ink4)),
          const SizedBox(width: 3),
        ],
        if (dotColor != null) ...[
          Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(shape: BoxShape.circle, color: dotColor),
          ),
          const SizedBox(width: 4),
        ],
        Text(
          text,
          style: Type.tiny(c).copyWith(
            color: color,
            fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ],
    );
  }
}

/// 默认隐形的小图标按钮。鼠标进来才出现，触屏设备常显。
class _GhostIcon extends StatefulWidget {
  const _GhostIcon({
    required this.visible,
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final bool visible;
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_GhostIcon> createState() => _GhostIconState();
}

class _GhostIconState extends State<_GhostIcon> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return AnimatedOpacity(
      opacity: widget.visible || _hover ? 1 : 0,
      duration: Motion.hover,
      curve: Motion.settle,
      child: Tooltip(
        message: widget.tooltip,
        waitDuration: const Duration(milliseconds: 600),
        child: MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: Container(
              width: 24,
              height: 24,
              margin: const EdgeInsets.only(left: 2),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Radii.sm),
                color: _hover ? c.paperSunk : Colors.transparent,
              ),
              child: Icon(widget.icon, size: 14, color: _hover ? c.ink : c.ink4),
            ),
          ),
        ),
      ),
    );
  }
}

String priorityLabel(int p) => switch (p) {
      2 => '紧急',
      1 => '高',
      -1 => '低',
      -2 => '很低',
      _ => '普通',
    };
