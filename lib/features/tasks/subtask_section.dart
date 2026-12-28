import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/toast.dart';
import '../../data/api_client.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';
import 'task_detail.dart';

/// 任务详情里的子任务区。
///
/// 服务端只允许一级子任务（子任务下不能再建），所以父任务才显示这一块；
/// 子任务自己的详情页不显示，避免出现「点进去还能再加一层」的假入口。
///
/// 没有单独的子任务列表端点：用 `GET /tasks?projectId=` 取回项目任务后
/// 按 `parentId == 当前任务` 过滤。列表接口本来就包含子任务（不过滤
/// parent_id），所以这一份数据总是最新的。
class SubtaskSection extends StatefulWidget {
  const SubtaskSection({
    super.key,
    required this.state,
    required this.toast,
    required this.taskId,
    required this.projectId,
    this.onChanged,
  });

  final AppState state;
  final ToastCenter toast;
  final String taskId;
  final String projectId;

  /// 子任务增删改后通知父页面（例如刷新子任务计数）。
  final VoidCallback? onChanged;

  @override
  State<SubtaskSection> createState() => _SubtaskSectionState();
}

class _SubtaskSectionState extends State<SubtaskSection> {
  List<Task> _items = const [];
  bool _loading = true;
  String? _error;
  bool _adding = false;
  String? _busyId;
  final _title = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _error == null;
      _error = null;
    });
    try {
      final page = await widget.state.api.tasks(
        projectId: widget.projectId,
        limit: 200,
      );
      if (!mounted) return;
      setState(() {
        _items = page.items.where((t) => t.parentId == widget.taskId).toList();
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _add() async {
    final title = _title.text.trim();
    if (title.isEmpty || _adding) return;
    setState(() => _adding = true);
    try {
      await widget.state.api.createTask(
        title: title,
        projectId: widget.projectId,
        parentId: widget.taskId,
      );
      _title.clear();
      widget.state.bumpRevision();
      widget.onChanged?.call();
      if (!mounted) return;
      widget.toast.success('已添加子任务');
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    } catch (e) {
      if (!mounted) return;
      widget.toast.error(e.toString());
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _toggle(Task t) async {
    if (_busyId != null) return;
    setState(() => _busyId = t.id);
    try {
      final next = t.status == TaskStatus.completed
          ? await widget.state.api.reopen(t.id)
          : await widget.state.api.complete(t.id);
      widget.state.bumpRevision(remindersChanged: true);
      widget.onChanged?.call();
      if (!mounted) return;
      setState(() {
        _items = _items.map((x) => x.id == next.id ? next : x).toList();
        _busyId = null;
      });
      if (next.status == TaskStatus.completed) {
        widget.toast.success('已完成');
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busyId = null);
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('子任务', style: Type.label(c)),
            if (_items.isNotEmpty) ...[
              const SizedBox(width: Space.x2),
              Text('${_items.length}', style: Type.tiny(c).copyWith(color: c.ink4)),
            ],
          ],
        ),
        const SizedBox(height: Space.x1),
        if (_loading)
          Text('读取子任务…', style: Type.tiny(c).copyWith(color: c.ink4))
        else if (_error != null)
          Row(
            children: [
              Expanded(child: Text(_error!, style: Type.tiny(c).copyWith(color: c.danger))),
              TextButton(
                onPressed: _load,
                style: TextButton.styleFrom(minimumSize: const Size(56, 32)),
                child: Text('重试', style: Type.tiny(c)),
              ),
            ],
          )
        else ...[
          for (final t in _items) _row(t, c),
          if (_items.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: Space.x1, bottom: Space.x1),
              child: Text('还没有子任务。', style: Type.tiny(c).copyWith(color: c.ink4)),
            ),
        ],
        const SizedBox(height: Space.x2),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _title,
                enabled: !_adding,
                style: Type.small(c).copyWith(color: c.ink),
                decoration: InputDecoration(
                  hintText: '添加子任务，回车确认',
                  hintStyle: Type.small(c).copyWith(color: c.ink4),
                  border: UnderlineInputBorder(borderSide: BorderSide(color: c.lineSoft)),
                  enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.lineSoft)),
                  focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.ink)),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: Space.x1),
                ),
                onSubmitted: (_) => _add(),
              ),
            ),
            const SizedBox(width: Space.x2),
            TextButton(
              onPressed: _adding ? null : _add,
              style: TextButton.styleFrom(minimumSize: const Size(48, 32)),
              child: Text(_adding ? '添加中' : '添加', style: Type.tiny(c)),
            ),
          ],
        ),
      ],
    );
  }

  Widget _row(Task t, AppColors c) {
    final done = t.status == TaskStatus.completed;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Semantics(
            button: true,
            checked: done,
            label: done ? '标记未完成：${t.title}' : '标记完成：${t.title}',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _busyId == t.id ? null : () => _toggle(t),
              child: SizedBox(
                width: 28,
                height: 28,
                child: Center(
                  child: Container(
                    width: 15,
                    height: 15,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: done ? c.ok : Colors.transparent,
                      border: Border.all(color: done ? c.ok : c.lineStrong, width: 1.4),
                    ),
                    child: done
                        ? Icon(Icons.check_rounded, size: 10, color: c.paper)
                        : null,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: Space.x1),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => TaskDetailPage.show(context, widget.state, widget.toast, t.id),
              child: Text(
                t.title,
                style: Type.small(c).copyWith(
                  color: done ? c.ink3 : c.ink,
                  decoration: done ? TextDecoration.lineThrough : null,
                  decorationColor: c.ink4,
                ),
              ),
            ),
          ),
          if (_busyId == t.id)
            const SizedBox(
              width: 11,
              height: 11,
              child: CircularProgressIndicator(strokeWidth: 1.4),
            ),
        ],
      ),
    );
  }
}
