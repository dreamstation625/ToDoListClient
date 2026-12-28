import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/toast.dart';
import '../../data/api_client.dart';
import '../../data/datetime.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';

/// 任务详情里的依赖与冲突区。
///
/// 三件事必须分清楚，混在一起会让用户误判：
///
/// 1. **前置 / 后续是两个方向。** 前者是「我被人挡着」，后者是「我挡着别人」。
///    合并成一个列表后，界面就分不清该显示「等待」还是「阻塞」。
/// 2. **`unscheduled` 是「判断不了」不是「没冲突」。** 任务缺了开始或完成
///    的一端时，冲突检查根本无从下手。界面上这必须是两句不同的话——
///    合并成「无冲突」会让用户以为排期没问题。
/// 3. **`blocked` 只看未完成且未取消的前置。** 前置被取消后不再算阻塞，
///    因为它永远不会被完成了，卡着没有意义。
class DependencySection extends StatefulWidget {
  const DependencySection({
    super.key,
    required this.state,
    required this.toast,
    required this.taskId,
  });

  final AppState state;
  final ToastCenter toast;
  final String taskId;

  @override
  State<DependencySection> createState() => _DependencySectionState();
}

class _DependencySectionState extends State<DependencySection> {
  TaskDependencies? _deps;
  ConflictResult? _conflicts;
  bool _loading = true;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final deps = await widget.state.api.dependencies(widget.taskId);
      // 冲突检查失败不该让整个依赖区消失——依赖关系本身仍然有用。
      ConflictResult? conf;
      try {
        conf = await widget.state.api.conflicts(widget.taskId);
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _deps = deps;
        _conflicts = conf;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      setState(() {
        _loading = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _addPredecessor() async {
    final picked = await _TaskPicker.show(
      context,
      state: widget.state,
      excludeId: widget.taskId,
      title: '选择前置任务',
    );
    if (picked == null) return;

    setState(() => _busy = true);
    try {
      await widget.state.api.addDependency(
        taskId: widget.taskId,
        predecessorId: picked.id,
      );
      if (!mounted) return;
      widget.toast.success('已添加前置');
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      // 成环是这里最常见的拒绝原因。给一句能对上号的话，
      // 而不是笼统的「请求失败」。
      widget.toast.error(
        e.code == 'dependency.cycle' ? '会形成循环依赖' : e.message,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removePredecessor(DependencyNode n) async {
    setState(() => _busy = true);
    try {
      await widget.state.api.removeDependency(
        taskId: widget.taskId,
        predecessorId: n.id,
      );
      if (!mounted) return;
      widget.toast.success('已移除前置');
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final deps = _deps;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('依赖', style: Type.label(c)),
            const Spacer(),
            if (_busy)
              const SizedBox(
                width: 11,
                height: 11,
                child: CircularProgressIndicator(strokeWidth: 1.4),
              )
            else
              _LinkButton(label: '加前置', icon: Icons.add_rounded, onTap: _addPredecessor),
          ],
        ),
        if (_loading)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.x2),
            child: Text('读取依赖…', style: Type.tiny(c).copyWith(color: c.ink4)),
          )
        else if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.x2),
            child: Row(
              children: [
                Expanded(child: Text(_error!, style: Type.tiny(c).copyWith(color: c.danger))),
                _LinkButton(label: '重试', onTap: _load),
              ],
            ),
          )
        else if (deps != null) ...[
          if (deps.blocked)
            Padding(
              padding: const EdgeInsets.only(top: Space.x2),
              child: Text(
                '被前置挡着，还不能开工',
                style: Type.tiny(c).copyWith(color: c.warn),
              ),
            ),
          if (deps.predecessors.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: Space.x2),
              child: Text('没有前置任务。', style: Type.tiny(c).copyWith(color: c.ink4)),
            )
          else
            for (final n in deps.predecessors)
              _NodeRow(
                node: n,
                onRemove: () => _removePredecessor(n),
              ),
          if (deps.successors.isNotEmpty) ...[
            const SizedBox(height: Space.x2),
            Text(
              '挡着 ${deps.successors.length} 条后续任务',
              style: Type.tiny(c).copyWith(color: c.ink4),
            ),
            for (final n in deps.successors)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '· ${n.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.tiny(c).copyWith(color: c.ink4),
                ),
              ),
          ],
          // 冲突。三态必须分开说：判断不了 / 有冲突 / 没冲突。
          if (_conflicts != null) ...[
            const SizedBox(height: Space.x3),
            if (_conflicts!.unscheduled)
              Text(
                _conflicts!.conflictReason.isNotEmpty
                    ? '排期不完整，无法判断冲突：${_conflicts!.conflictReason}'
                    : '排期不完整，无法判断冲突',
                style: Type.tiny(c).copyWith(color: c.ink4, height: 1.4),
              )
            else if (_conflicts!.conflicts.isNotEmpty)
              for (final f in _conflicts!.conflicts)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    '与「${f.title}」重叠'
                    '${f.start != null && f.end != null ? '（${clockTime(f.start!)}–${clockTime(f.end!)}）' : ''}',
                    style: Type.tiny(c).copyWith(color: c.warn),
                  ),
                ),
          ],
        ],
      ],
    );
  }
}

class _NodeRow extends StatefulWidget {
  const _NodeRow({required this.node, required this.onRemove});

  final DependencyNode node;
  final VoidCallback onRemove;

  @override
  State<_NodeRow> createState() => _NodeRowState();
}

class _NodeRowState extends State<_NodeRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final n = widget.node;

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: Motion.hover,
        curve: Motion.settle,
        color: _hover ? c.paperSunk : Colors.transparent,
        padding: const EdgeInsets.symmetric(vertical: Space.x2, horizontal: Space.x1),
        child: Row(
          children: [
            // 未完成的前置会真的挡住开工，用实心点标出来。
            Icon(
              n.open ? Icons.radio_button_unchecked : Icons.check_circle_outline,
              size: 13,
              color: n.open ? c.warn : c.ok,
            ),
            const SizedBox(width: Space.x3),
            Expanded(
              child: Text(
                n.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.small(c).copyWith(color: c.ink2),
              ),
            ),
            AnimatedOpacity(
              opacity: _hover ? 1 : 0.5,
              duration: Motion.hover,
              child: GestureDetector(
                onTap: widget.onRemove,
                behavior: HitTestBehavior.opaque,
                child: SizedBox(
                  width: 28,
                  height: 28,
                  child: Icon(Icons.close_rounded, size: 14, color: c.ink4),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 选一条任务。用搜索而不是全量列表：任务多起来之后，
/// 从几百条里翻找是不现实的。
class _TaskPicker extends StatefulWidget {
  const _TaskPicker({
    required this.state,
    required this.excludeId,
    required this.title,
  });

  final AppState state;
  final String excludeId;
  final String title;

  static Future<Task?> show(
    BuildContext context, {
    required AppState state,
    required String excludeId,
    required String title,
  }) {
    return showDialog<Task>(
      context: context,
      builder: (_) => _TaskPicker(state: state, excludeId: excludeId, title: title),
    );
  }

  @override
  State<_TaskPicker> createState() => _TaskPickerState();
}

class _TaskPickerState extends State<_TaskPicker> {
  final _controller = TextEditingController();
  List<Task> _results = const [];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _search('');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search(String q) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await widget.state.api.tasks(
        search: q.isEmpty ? null : q,
        limit: 30,
      );
      if (!mounted) return;
      setState(() {
        _results = page.items.where((t) => t.id != widget.excludeId).toList();
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      setState(() {
        _loading = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return AlertDialog(
      backgroundColor: c.surface,
      titlePadding: const EdgeInsets.fromLTRB(Space.x5, Space.x5, Space.x5, 0),
      contentPadding: const EdgeInsets.fromLTRB(Space.x5, Space.x3, Space.x5, 0),
      title: Text(widget.title, style: Type.title(c).copyWith(fontSize: 17)),
      content: SizedBox(
        width: 380,
        height: 380,
        child: Column(
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              style: Type.body(c),
              onSubmitted: _search,
              decoration: InputDecoration(
                isDense: true,
                hintText: '搜索任务标题',
                hintStyle: Type.body(c).copyWith(color: c.ink4),
                border: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
                enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
                focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: c.ink)),
                contentPadding: const EdgeInsets.symmetric(vertical: Space.x2),
              ),
            ),
            const SizedBox(height: Space.x2),
            Expanded(
              child: _loading
                  ? const Center(
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 1.4),
                      ),
                    )
                  : _error != null
                      ? Center(
                          child: Text(_error!, style: Type.tiny(c).copyWith(color: c.danger)),
                        )
                      : _results.isEmpty
                          ? Center(
                              child: Text('没有匹配的任务',
                                  style: Type.tiny(c).copyWith(color: c.ink4)),
                            )
                          : ListView.builder(
                              itemCount: _results.length,
                              itemBuilder: (_, i) {
                                final t = _results[i];
                                return InkWell(
                                  onTap: () => Navigator.of(context).pop(t),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: Space.x3,
                                      horizontal: Space.x1,
                                    ),
                                    child: Text(
                                      t.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Type.small(c).copyWith(color: c.ink2),
                                    ),
                                  ),
                                );
                              },
                            ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('取消', style: Type.small(c).copyWith(color: c.ink2)),
        ),
      ],
    );
  }
}

class _LinkButton extends StatelessWidget {
  const _LinkButton({required this.label, required this.onTap, this.icon});

  final String label;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.x1, vertical: Space.x1),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 14, color: c.ink3),
              const SizedBox(width: 1),
            ],
            Text(label, style: Type.tiny(c).copyWith(color: c.ink2)),
          ],
        ),
      ),
    );
  }
}
