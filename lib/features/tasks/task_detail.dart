import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/toast.dart';
import '../../data/api_client.dart';
import '../../data/datetime.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';
import 'attachment_section.dart';
import 'dependency_section.dart';
import 'recurrence_section.dart';
import 'reminder_section.dart';
import 'worklog_section.dart';
import '../connect/connect_page.dart';
import 'task_row.dart' show priorityLabel;

/// 任务详情。
///
/// 三条硬性要求，来自文档第 5 节与第 6 节：
///   1. 保存冲突（409）时必须**保留用户输入**，由用户核对后重新保存；
///   2. 状态转换不走 PATCH，走独立端点；
///   3. 排期改期与状态转换各自只有一种含义，不要在一次提交里混着做。
///
/// 因此这里维护两份数据：`_server`（服务端确认过的）与编辑中的草稿。
/// 只有点「保存」才动服务端，中途发生 409 时草稿不受影响。
class TaskDetailSheet extends StatefulWidget {
  const TaskDetailSheet({
    super.key,
    required this.state,
    required this.toast,
    required this.taskId,
  });

  final AppState state;
  final ToastCenter toast;
  final String taskId;

  static Future<void> show(
    BuildContext context,
    AppState state,
    ToastCenter toast,
    String taskId,
  ) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    if (wide) {
      return showDialog<void>(
        context: context,
        barrierColor: AppTheme.of(context).colors.scrim,
        builder: (_) => Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          insetPadding: const EdgeInsets.all(Space.x6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640, maxHeight: 760),
            child: TaskDetailSheet(state: state, toast: toast, taskId: taskId),
          ),
        ),
      );
    }
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      // 不套 DraggableScrollableSheet：它要求内部用它的 scrollController，
      // 而详情里的正文与标题都是独立的可滚动/多行控件，两者抢手势的结果是
      // 弹层既拖不动、内部也滚不顺。固定高度的底部抽屉在这里更稳。
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.94,
        alignment: Alignment.bottomCenter,
        child: TaskDetailSheet(state: state, toast: toast, taskId: taskId),
      ),
    );
  }

  @override
  State<TaskDetailSheet> createState() => _TaskDetailSheetState();
}

class _TaskDetailSheetState extends State<TaskDetailSheet> {
  Task? _server;
  bool _loading = true;
  String? _loadError;
  bool _saving = false;
  bool _transitioning = false;

  /// 冲突提示。非空时界面顶部出现一条说明，草稿保留。
  String? _conflict;

  final _title = TextEditingController();
  final _body = TextEditingController();
  final _estimate = TextEditingController();
  final _startDate = TextEditingController();
  final _startTime = TextEditingController();
  final _endDate = TextEditingController();
  final _endTime = TextEditingController();
  int _priority = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    _estimate.dispose();
    _startDate.dispose();
    _startTime.dispose();
    _endDate.dispose();
    _endTime.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final task = await widget.state.api.task(widget.taskId);
      if (!mounted) return;
      setState(() {
        _server = task;
        _hydrate(task);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = e.toString();
        _loading = false;
      });
    }
  }

  void _hydrate(Task t) {
    _title.text = t.title;
    _body.text = t.body;
    _estimate.text = t.estimateMinutes?.toString() ?? '';
    _startDate.text = planInputDate(t.plannedStart);
    _startTime.text = planInputTime(t.plannedStart);
    _endDate.text = planInputDate(t.plannedEnd);
    _endTime.text = planInputTime(t.plannedEnd);
    _priority = t.priority;
  }

  bool get _dirty {
    final s = _server;
    if (s == null) return false;
    final tz = widget.state.timeZone;
    final start = buildPlan(_startDate.text, _startTime.text, tz);
    final end = buildPlan(_endDate.text, _endTime.text, tz);
    if (_title.text.trim() != s.title) return true;
    if (_body.text != s.body) return true;
    if (_priority != s.priority) return true;
    if (_estimate.text.trim() != (s.estimateMinutes?.toString() ?? '')) return true;
    if ((start?.key ?? '') != (s.plannedStart?.key ?? '')) return true;
    if ((end?.key ?? '') != (s.plannedEnd?.key ?? '')) return true;
    return false;
  }

  Future<void> _save() async {
    final s = _server;
    if (s == null || _saving) return;
    final title = _title.text.trim();
    if (title.isEmpty) {
      widget.toast.error('标题不能为空');
      return;
    }

    setState(() {
      _saving = true;
      _conflict = null;
    });

    final tz = widget.state.timeZone;
    final start = buildPlan(_startDate.text, _startTime.text, tz);
    final end = buildPlan(_endDate.text, _endTime.text, tz);

    // 两端都填了时刻时校验先后。只填一端或日期精度不校验——
    // 「27 日到 27 日」是合法的单日任务。
    if (start != null && end != null && start.at != null && end.at != null) {
      final a = DateTime.tryParse(start.at!);
      final b = DateTime.tryParse(end.at!);
      if (a != null && b != null && a.isAfter(b)) {
        setState(() => _saving = false);
        widget.toast.error('开始时间不能晚于截止时间');
        return;
      }
    }

    try {
      final updated = await widget.state.api.patchTask(
        s.id,
        version: s.version,
        title: title,
        body: _body.text,
        priority: _priority,
        plannedStart: start,
        plannedEnd: end,
        clearPlannedStart: start == null,
        clearPlannedEnd: end == null,
        estimateMinutes: int.tryParse(_estimate.text.trim()),
        clearEstimate: _estimate.text.trim().isEmpty,
      );
      widget.state.bumpRevision(remindersChanged: true);
      if (!mounted) return;
      setState(() {
        _server = updated;
        _hydrate(updated);
        _saving = false;
      });
      widget.toast.show('已保存');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        // 409 时草稿一个字都不动，只把服务端最新状态另存一份，
        // 让用户能对比后再决定。这是文档 C02 的验收要求。
        if (e.isConflict) {
          _conflict = '这条任务已在别处修改，你的输入已保留。点「载入最新」可以看到对方改成了什么。';
        }
      });
      if (e.isConflict) {
        _refreshServerSilently();
      } else if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
      } else {
        widget.toast.error(e.message);
      }
    }
  }

  /// 冲突后静默拉一次最新版本，但**不覆盖草稿**。
  Future<void> _refreshServerSilently() async {
    try {
      final fresh = await widget.state.api.task(widget.taskId);
      if (!mounted) return;
      setState(() => _server = fresh);
    } on ApiException {
      /* 拉不到就维持现状，不打断用户 */
    }
  }

  Future<void> _transition(String action) async {
    final s = _server;
    if (s == null || _transitioning) return;
    setState(() => _transitioning = true);
    try {
      final next = switch (action) {
        'complete' => await widget.state.api.complete(s.id),
        'reopen' => await widget.state.api.reopen(s.id),
        'start' => await widget.state.api.start(s.id),
        'cancel' => await widget.state.api.cancel(s.id),
        _ => s,
      };
      widget.state.bumpRevision(remindersChanged: true);
      if (!mounted) return;
      setState(() {
        _server = next;
        _hydrate(next);
        _transitioning = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _transitioning = false);
      // 有未完成前置时后端返回 409 + dependency.blocked。
      // 这句提示必须说清「不是出错了，是顺序不对」。
      if (e.code == 'dependency.blocked') {
        widget.toast.error('还有未完成的前置任务，先做完它们');
      } else {
        widget.toast.error(e.message);
      }
    }
  }

  Future<void> _delete() async {
    final s = _server;
    if (s == null) return;
    final ok = await _confirmDelete(s);
    if (ok != true) return;
    try {
      await widget.state.api.deleteTask(s.id, version: s.version);
      widget.state.bumpRevision(remindersChanged: true);
      if (!mounted) return;
      widget.toast.show('已移入回收站');
      Navigator.of(context).pop();
    } on ApiException catch (e) {
      if (!mounted) return;
      widget.toast.error(e.isConflict ? '任务已在别处修改，请重新打开' : e.message);
    }
  }

  Future<bool?> _confirmDelete(Task t) {
    final c = AppTheme.of(context).colors;
    return showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: c.surface,
        title: Text('删除这条任务？', style: Type.title(c)),
        content: Text(
          t.childCount > 0
              ? '它的 ${t.childCount} 条子任务会一并进入回收站，30 天内可以恢复。'
              : '会进入回收站，30 天内可以恢复。',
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
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final wide = MediaQuery.sizeOf(context).width >= 900;

    final shell = Container(
      decoration: BoxDecoration(
        color: c.surface,
        border: wide ? Border.all(color: c.line) : null,
        borderRadius: wide
            ? BorderRadius.circular(Radii.md)
            : const BorderRadius.vertical(top: Radius.circular(Radii.md)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _head(c),
          if (_conflict != null) _conflictBar(c),
          Flexible(child: _content(c)),
          _foot(c),
        ],
      ),
    );

    return wide
        ? Material(color: Colors.transparent, child: shell)
        : SafeArea(top: false, child: shell);
  }

  Widget _head(AppColors c) {
    final s = _server;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.x5, Space.x3, Space.x3, 0),
      child: Row(
        children: [
          if (s != null) _StatusTick(status: s.status, busy: _transitioning, onTap: () {
            _transition(s.status == TaskStatus.completed ? 'reopen' : 'complete');
          }),
          const SizedBox(width: Space.x3),
          Text(s?.status.label ?? '载入中', style: Type.label(c)),
          const SizedBox(width: Space.x3),
          if (s != null && s.status.isOpen && !s.overdue)
            _QuietAction(label: '开始', onTap: () => _transition('start')),
          if (s != null && s.overdue)
            Text('已逾期', style: Type.tiny(c).copyWith(color: c.danger, fontWeight: FontWeight.w600)),
          const Spacer(),
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: Icon(Icons.close_rounded, size: 18, color: c.ink3),
            splashRadius: 18,
            tooltip: '关闭',
          ),
        ],
      ),
    );
  }

  Widget _conflictBar(AppColors c) {
    return Container(
      margin: const EdgeInsets.fromLTRB(Space.x5, Space.x3, Space.x5, 0),
      padding: const EdgeInsets.all(Space.x3),
      decoration: BoxDecoration(
        color: c.warnSoft,
        border: Border(left: BorderSide(color: c.warn, width: 2)),
        borderRadius: const BorderRadius.only(
          topRight: Radius.circular(Radii.sm),
          bottomRight: Radius.circular(Radii.sm),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Text(_conflict!, style: Type.tiny(c).copyWith(color: c.warn))),
          const SizedBox(width: Space.x2),
          _QuietAction(
            label: '载入最新',
            onTap: () {
              final s = _server;
              if (s != null) {
                setState(() {
                  _hydrate(s);
                  _conflict = null;
                });
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _content(AppColors c) {
    if (_loading) {
      return Padding(
        padding: const EdgeInsets.all(Space.x5),
        child: Align(alignment: Alignment.centerLeft, child: Text('载入中', style: Type.label(c))),
      );
    }
    if (_loadError != null) {
      return Padding(
        padding: const EdgeInsets.all(Space.x5),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_loadError!, style: Type.small(c).copyWith(color: c.danger)),
            const SizedBox(height: Space.x3),
            GhostButton(label: '重试', onTap: _load),
          ],
        ),
      );
    }

    return SingleChildScrollView(
      // 底部多留一段：内容区的末尾是「删除/取消任务」这类按钮，
      // 只给 Space.x5 会被固定的底部操作条压住，滚到底也点不到。
      padding: const EdgeInsets.fromLTRB(Space.x5, Space.x3, Space.x5, Space.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _title,
            style: Type.displaySmall(c).copyWith(fontSize: 26),
            maxLines: null,
            decoration: InputDecoration(
              hintText: '标题',
              hintStyle: Type.displaySmall(c).copyWith(fontSize: 26, color: c.ink4),
              border: UnderlineInputBorder(borderSide: BorderSide(color: c.lineSoft)),
              enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.lineSoft)),
              focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.ink)),
              contentPadding: const EdgeInsets.only(bottom: Space.x3),
              isDense: true,
            ),
          ),
          const SizedBox(height: Space.x5),
          _SectionLabel('计划', c),
          _planRow('开始', _startDate, _startTime, c),
          const SizedBox(height: Space.x2),
          _planRow('截止', _endDate, _endTime, c),
          const SizedBox(height: Space.x5),
          _SectionLabel('优先级', c),
          const SizedBox(height: Space.x2),
          // 用 Wrap 的 alignment 而不是让子项撑满：优先级是一组平级选项，
          // 每个胶囊应该只包住自己的两个字。撑满整行会让它看起来像
          // 一列纵向的单选条目，丢掉「这是并列选项」的含义。
          Wrap(
            spacing: Space.x2,
            runSpacing: Space.x2,
            alignment: WrapAlignment.start,
            children: [2, 1, 0, -1, -2]
                .map((p) => _PriorityChip(
                      label: priorityLabel(p),
                      selected: _priority == p,
                      onTap: () => setState(() => _priority = p),
                    ))
                .toList(),
          ),
          const SizedBox(height: Space.x5),
          Row(
            children: [
              _SectionLabel('说明', c),
              const SizedBox(width: Space.x2),
              Text('Markdown', style: Type.tiny(c).copyWith(color: c.ink4)),
            ],
          ),
          const SizedBox(height: Space.x1),
          TextField(
            controller: _body,
            style: Type.bodyDim(c),
            maxLines: null,
            minLines: 4,
            decoration: InputDecoration(
              hintText: '补充上下文、清单或链接…',
              hintStyle: Type.bodyDim(c).copyWith(color: c.ink4),
              border: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(vertical: Space.x2),
              isDense: true,
            ),
          ),
          if (_server != null) ...[
            const SizedBox(height: Space.x5),
            DependencySection(
              state: widget.state,
              toast: widget.toast,
              taskId: widget.taskId,
            ),
          ],
          // 重复放在提醒之前：先定「多久重复一次」，再定「每次怎么提醒」，
          // 顺序符合用户的思考顺序。
          if (_server != null) ...[
            const SizedBox(height: Space.x5),
            RecurrenceSection(
              state: widget.state,
              toast: widget.toast,
              taskId: widget.taskId,
              projectId: _server!.projectId,
              anchorDate: _anchorDate(_server!),
            ),
          ],
          const SizedBox(height: Space.x5),
          ReminderSection(
            state: widget.state,
            toast: widget.toast,
            taskId: widget.taskId,
          ),
          const SizedBox(height: Space.x5),
          // 附件放在「预计工时」之前：说明之后紧接「这条任务带什么料」，
          // 比排在一堆数字后面更符合阅读顺序。
          AttachmentSection(
            state: widget.state,
            toast: widget.toast,
            taskId: widget.taskId,
          ),
          const SizedBox(height: Space.x5),
          // 工时放在预计工时之上：实际记了多少比估了多少更常被看。
          WorkLogSection(
            state: widget.state,
            toast: widget.toast,
            taskId: widget.taskId,
          ),
          const SizedBox(height: Space.x5),
          _SectionLabel('预计工时', c),
          const SizedBox(height: Space.x1),
          Row(
            children: [
              SizedBox(
                width: 96,
                child: TextField(
                  controller: _estimate,
                  keyboardType: TextInputType.number,
                  style: Type.body(c),
                  decoration: InputDecoration(
                    hintText: '分钟',
                    hintStyle: Type.body(c).copyWith(color: c.ink4),
                    border: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
                    enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
                    focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.ink)),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: Space.x1),
                  ),
                ),
              ),
              const SizedBox(width: Space.x3),
              if (_server?.estimateMinutes != null)
                Text(compactMinutes(_server!.estimateMinutes!), style: Type.tiny(c)),
            ],
          ),
          const SizedBox(height: Space.x6),
          Divider(color: c.lineSoft, height: 1),
          const SizedBox(height: Space.x3),
          Row(
            children: [
              if (_server != null)
                Text(
                  '创建于 ${shortDate(isoDate(_server!.createdAt))}',
                  style: Type.tiny(c).copyWith(color: c.ink4),
                ),
              const Spacer(),
              if (_server != null && _server!.status.isOpen)
                GhostButton(
                  label: '取消任务',
                  danger: true,
                  onTap: () => _transition('cancel'),
                ),
              const SizedBox(width: Space.x2),
              GhostButton(label: '删除', danger: true, icon: Icons.delete_outline_rounded, onTap: _delete),
            ],
          ),
        ],
      ),
    );
  }

  /// 重复系列的起点。
  ///
  /// 优先排期开始，其次截止，都没有就用今天。用「今天」而不是空：
  /// 空会让服务端拒绝，而用户点了「设置重复」时心里想的通常是
  /// 「从现在开始」，不是「从某个还没定的日子开始」。
  static String _anchorDate(Task t) {
    final start = t.plannedStart;
    if (start != null && start.kind == PlanKind.date && (start.date?.isNotEmpty ?? false)) {
      return start.date!;
    }
    final end = t.plannedEnd;
    if (end != null && end.kind == PlanKind.date && (end.date?.isNotEmpty ?? false)) {
      return end.date!;
    }
    // 带时刻的排期取本地日期部分。
    final at = start?.at ?? end?.at;
    if (at != null) {
      final dt = DateTime.tryParse(at);
      if (dt != null) return isoDate(dt.toLocal());
    }
    return todayIso();
  }

  Widget _planRow(String key, TextEditingController date, TextEditingController time, AppColors c) {
    return Row(
      children: [
        SizedBox(width: 40, child: Text(key, style: Type.small(c))),
        Expanded(
          child: _DateField(controller: date, hint: '未设置', colors: c),
        ),
        const SizedBox(width: Space.x2),
        SizedBox(
          width: 84,
          child: _DateField(controller: time, hint: '时刻', colors: c, isTime: true),
        ),
      ],
    );
  }

  Widget _foot(AppColors c) {
    if (_loading || _loadError != null || _server == null) {
      return const SizedBox.shrink();
    }
    return Container(
      padding: EdgeInsets.fromLTRB(
        Space.x5,
        Space.x3,
        Space.x5,
        Space.x3 + MediaQuery.paddingOf(context).bottom,
      ),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.line)),
      ),
      child: Row(
        children: [
          if (_dirty)
            Text('有未保存的修改', style: Type.tiny(c).copyWith(color: c.ink3)),
          const Spacer(),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            style: TextButton.styleFrom(minimumSize: const Size(56, 40)),
            child: Text('关闭', style: Type.small(c).copyWith(color: c.ink2)),
          ),
          const SizedBox(width: Space.x2),
          PrimaryButton(
            label: _saving ? '保存中' : '保存',
            busy: _saving,
            enabled: _dirty,
            onTap: _save,
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text, this.c);

  final String text;
  final AppColors c;

  @override
  Widget build(BuildContext context) => Text(text, style: Type.label(c));
}

class _StatusTick extends StatelessWidget {
  const _StatusTick({required this.status, required this.busy, required this.onTap});

  final TaskStatus status;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final done = status == TaskStatus.completed;
    return Semantics(
      button: true,
      checked: done,
      label: done ? '标记为未完成' : '标记完成',
      child: GestureDetector(
        onTap: busy ? null : onTap,
        child: AnimatedContainer(
          duration: Motion.hover,
          curve: Motion.settle,
          width: 20,
          height: 20,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: done ? c.ok : Colors.transparent,
            border: Border.all(color: done ? c.ok : c.lineStrong, width: 1.5),
          ),
          child: AnimatedScale(
            scale: done ? 1 : 0.5,
            duration: Motion.expand,
            curve: Motion.spring,
            child: Icon(Icons.check_rounded, size: 13, color: c.paper),
          ),
        ),
      ),
    );
  }
}

class _PriorityChip extends StatelessWidget {
  const _PriorityChip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    // 用 Align 打断父级传下来的紧约束。上层是 Column（crossAxisAlignment
    // 默认 center 时子项仍会被拉伸到最大宽），不加这一层的话每个胶囊
    // 都会被撑成整行宽，看起来像纵向列表而不是并列选项。
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: Motion.hover,
        curve: Motion.settle,
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: Space.x3),
        // 关键：不给 alignment。AnimatedContainer 一旦设了 alignment，
        // 内部会 expand 到约束允许的最大宽度，于是每个胶囊都被拉成整行宽，
        // 一排并列选项看起来像纵向单选列表。宽度交给内容自己决定。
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

class _QuietAction extends StatelessWidget {
  const _QuietAction({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        minimumSize: const Size(56, 32),
        padding: const EdgeInsets.symmetric(horizontal: Space.x2),
        foregroundColor: c.ink2,
      ),
      child: Text(label, style: Type.tiny(c).copyWith(color: c.ink2)),
    );
  }
}

/// 日期/时间输入。用系统选择器而不是自绘日历：日期选择器的
/// 交互约定已经高度标准化，自己画一个只会让人找不到「今天」按钮。
class _DateField extends StatelessWidget {
  const _DateField({
    required this.controller,
    required this.hint,
    required this.colors,
    this.isTime = false,
  });

  final TextEditingController controller;
  final String hint;
  final AppColors colors;
  final bool isTime;

  Future<void> _pick(BuildContext context) async {
    if (isTime) {
      final parts = controller.text.split(':');
      final picked = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(
          hour: int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? 9,
          minute: int.tryParse(parts.length > 1 ? parts[1] : '') ?? 0,
        ),
      );
      if (picked != null) {
        controller.text =
            '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
      }
      return;
    }
    final current = parseIsoDateOrNull(controller.text);
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null) controller.text = isoDate(picked);
  }

  static DateTime? parseIsoDateOrNull(String s) {
    if (s.isEmpty) return null;
    final parts = s.split('-');
    if (parts.length != 3) return null;
    return DateTime(
      int.tryParse(parts[0]) ?? 1970,
      int.tryParse(parts[1]) ?? 1,
      int.tryParse(parts[2]) ?? 1,
    );
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => _pick(context),
      child: AbsorbPointer(
        child: TextField(
          controller: controller,
          style: Type.small(colors).copyWith(color: colors.ink),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: Type.small(colors).copyWith(color: colors.ink4),
            border: UnderlineInputBorder(borderSide: BorderSide(color: colors.lineSoft)),
            enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: colors.lineSoft)),
            focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: colors.ink)),
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(vertical: Space.x1),
          ),
        ),
      ),
    );
  }
}
