import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/home_shell.dart';
import '../../app/toast.dart';
import '../../data/api_client.dart';
import '../../data/datetime.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';

/// 回收站。
///
/// 入口放在设置里而不是主导航：这是低频的补救操作，日常不需要看到。
/// 但它必须存在且可达——误删之后找不到地方恢复，用户只能去服务端
/// 手动改库。
///
/// 两个交互决定：
///
/// 1. **子任务不显示独立恢复按钮。** 它是跟着父任务一起进来的，
///    单独恢复服务端会把它提升为根级任务——语义上能用，但用户
///    通常想要的是「把那个父任务整个拿回来」。所以子任务只标注
///    「随父任务删除」，点父任务恢复即可。
/// 2. **清空要循环调用。** 服务端一次只清一批并返回本次条数，
///    只调一次会让用户以为「清空」只删掉了一部分。
class TrashPage extends StatefulWidget {
  const TrashPage({
    super.key,
    required this.state,
    required this.toast,
    this.onClose,
  });

  final AppState state;
  final ToastCenter toast;
  final VoidCallback? onClose;

  @override
  State<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends State<TrashPage> {
  List<TrashedTask> _items = const [];
  int _total = 0;
  bool _loading = true;
  String? _error;
  String? _busyId;
  bool _purging = false;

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
      final res = await widget.state.api.trash(limit: 200);
      if (!mounted) return;
      setState(() {
        _items = res.items;
        _total = res.total;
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

  Future<void> _restore(TrashedTask t) async {
    setState(() => _busyId = t.id);
    try {
      await widget.state.api.restoreTrashed(t.id);
      widget.state.bumpRevision(remindersChanged: true);
      if (!mounted) return;
      setState(() {
        _items = _items.where((x) => x.id != t.id).toList();
        _total = (_total - 1).clamp(0, 1 << 30);
      });
      widget.toast.success('已恢复');
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _purgeOne(TrashedTask t) async {
    final ok = await _confirm(
      title: '彻底删除',
      body: '「${t.title}」将被永久删除，无法恢复。',
      action: '删除',
    );
    if (!ok) return;

    setState(() => _busyId = t.id);
    try {
      await widget.state.api.purgeTrashed(t.id);
      if (!mounted) return;
      setState(() {
        _items = _items.where((x) => x.id != t.id).toList();
        _total = (_total - 1).clamp(0, 1 << 30);
      });
      widget.toast.success('已删除');
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _purgeAll() async {
    final ok = await _confirm(
      title: '清空回收站',
      body: '$_total 条任务将被永久删除，无法恢复。',
      action: '清空',
    );
    if (!ok) return;

    setState(() => _purging = true);
    var removed = 0;
    try {
      // 服务端一次只清一批。循环到返回 0 为止，否则用户会看到
      // 「点了清空但还剩一半」。
      for (var i = 0; i < 100; i++) {
        final n = await widget.state.api.purgeAllTrash();
        removed += n;
        if (n == 0) break;
      }
      if (!mounted) return;
      if (removed > 0) {
        widget.toast.success('已清空 $removed 条');
      } else {
        widget.toast.show('回收站已经是空的');
      }
      await _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    } finally {
      if (mounted) setState(() => _purging = false);
    }
  }

  Future<bool> _confirm({
    required String title,
    required String body,
    required String action,
  }) async {
    final c = AppTheme.of(context).colors;
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: c.surface,
        title: Text(title, style: Type.title(c).copyWith(fontSize: 17)),
        content: Text(body, style: Type.small(c).copyWith(color: c.ink2, height: 1.6)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('取消', style: Type.small(c).copyWith(color: c.ink2)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(action, style: Type.small(c).copyWith(color: c.danger)),
          ),
        ],
      ),
    );
    return r ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final width = MediaQuery.sizeOf(context).width;
    final pad = width >= 760 ? Space.x8 : Space.x5;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(pad, Space.x4, pad, Space.x2),
          child: Row(
            children: [
              _IconButton(
                icon: Icons.arrow_back_rounded,
                tooltip: '返回',
                onTap: widget.onClose ?? () => Navigator.of(context).maybePop(),
              ),
              const SizedBox(width: Space.x2),
              Text('回收站', style: width >= 760 ? Type.displaySmall(c) : Type.title(c)),
              if (_total > 0) ...[
                const SizedBox(width: Space.x3),
                Text('$_total', style: Type.tiny(c).copyWith(color: c.ink4)),
              ],
            ],
          ),
        ),
        if (_items.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(pad, Space.x2, pad, Space.x3),
            child: Row(
              children: [
                Text('删除的任务可在这里恢复', style: Type.tiny(c).copyWith(color: c.ink4)),
                const Spacer(),
                if (_purging)
                  Row(
                    children: [
                      const SizedBox(
                        width: 11,
                        height: 11,
                        child: CircularProgressIndicator(strokeWidth: 1.4),
                      ),
                      const SizedBox(width: Space.x2),
                      Text('清空中', style: Type.tiny(c).copyWith(color: c.ink3)),
                    ],
                  )
                else
                  GestureDetector(
                    onTap: _purgeAll,
                    behavior: HitTestBehavior.opaque,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: Space.x1, vertical: Space.x1),
                      child: Text('清空', style: Type.small(c).copyWith(color: c.danger)),
                    ),
                  ),
              ],
            ),
          ),
        Divider(height: 1, thickness: 1, color: c.line),
        Expanded(child: _body(c, pad)),
      ],
    );
  }

  Widget _body(AppColors c, double pad) {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 1.5),
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.x8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off_rounded, size: 26, color: c.ink4),
              const SizedBox(height: Space.x3),
              Text(_error!, textAlign: TextAlign.center,
                  style: Type.small(c).copyWith(color: c.ink3, height: 1.6)),
              const SizedBox(height: Space.x4),
              TextButton(
                onPressed: _load,
                child: Text('重试', style: Type.small(c).copyWith(color: c.ink)),
              ),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.delete_outline_rounded, size: 26, color: c.ink4),
            const SizedBox(height: Space.x3),
            Text('回收站是空的', style: Type.title(c).copyWith(fontSize: 17)),
          ],
        ),
      );
    }

    return ListView.separated(
      padding: EdgeInsets.fromLTRB(pad, Space.x2, pad, kBottomInset(context)),
      itemCount: _items.length,
      separatorBuilder: (_, __) => Divider(height: 1, thickness: 1, color: c.lineSoft),
      itemBuilder: (_, i) => _TrashRow(
        item: _items[i],
        busy: _busyId == _items[i].id,
        onRestore: () => _restore(_items[i]),
        onPurge: () => _purgeOne(_items[i]),
      ),
    );
  }
}

class _TrashRow extends StatefulWidget {
  const _TrashRow({
    required this.item,
    required this.busy,
    required this.onRestore,
    required this.onPurge,
  });

  final TrashedTask item;
  final bool busy;
  final VoidCallback onRestore;
  final VoidCallback onPurge;

  @override
  State<_TrashRow> createState() => _TrashRowState();
}

class _TrashRowState extends State<_TrashRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final t = widget.item;

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: Motion.hover,
        curve: Motion.settle,
        color: _hover ? c.paperSunk : Colors.transparent,
        padding: const EdgeInsets.symmetric(vertical: Space.x3, horizontal: Space.x1),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Type.body(c).copyWith(color: c.ink2),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Text(
                        t.deletedAt == null ? '已删除' : '${shortDate(isoDate(t.deletedAt!))} 删除',
                        style: Type.tiny(c).copyWith(color: c.ink4),
                      ),
                      if (t.isChild) ...[
                        const SizedBox(width: Space.x2),
                        Text('·', style: Type.tiny(c).copyWith(color: c.ink4)),
                        const SizedBox(width: Space.x2),
                        // 子任务是跟着父任务一起进来的。说清这一点，
                        // 用户就不会去点它的恢复按钮（那里也没有）。
                        Text('随父任务删除', style: Type.tiny(c).copyWith(color: c.ink4)),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            if (widget.busy)
              const SizedBox(
                width: 11,
                height: 11,
                child: CircularProgressIndicator(strokeWidth: 1.4),
              )
            else
              AnimatedOpacity(
                opacity: _hover ? 1 : 0.6,
                duration: Motion.hover,
                child: Row(
                  children: [
                    GestureDetector(
                      onTap: widget.onRestore,
                      behavior: HitTestBehavior.opaque,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: Space.x2, vertical: Space.x1),
                        child: Text('恢复', style: Type.tiny(c).copyWith(color: c.ink2)),
                      ),
                    ),
                    GestureDetector(
                      onTap: widget.onPurge,
                      behavior: HitTestBehavior.opaque,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: Space.x2, vertical: Space.x1),
                        child: Text('删除', style: Type.tiny(c).copyWith(color: c.danger)),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _IconButton extends StatefulWidget {
  const _IconButton({required this.icon, required this.tooltip, required this.onTap});

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_IconButton> createState() => _IconButtonState();
}

class _IconButtonState extends State<_IconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Radii.sm),
              color: _hover ? c.paperSunk : Colors.transparent,
            ),
            child: Icon(widget.icon, size: 17, color: _hover ? c.ink : c.ink3),
          ),
        ),
      ),
    );
  }
}
