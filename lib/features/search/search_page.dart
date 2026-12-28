import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/home_shell.dart';
import '../../app/toast.dart';
import '../../data/api_client.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';
import '../tasks/task_detail.dart';
import '../tasks/task_row.dart';

/// 搜索。
///
/// 设计上有三个决定需要说明：
///
/// 1. **搜索走后端 `/tasks?search=`，不在本地过滤。**
///    本地只有当前页（默认 100 条），拿它筛会给出「搜不到但其实有」的
///    假阴性；而这个界面的全部价值就是「能不能找到」。
///
/// 2. **输入即搜，但不逐字发请求。**
///    中文输入法在拼音阶段会连续触发 `onChanged`（`zhongwen` → `中文`），
///    逐字发请求会打出十几条无效查询，既慢又会因为乱序返回而闪结果。
///    这里等输入法组词结束（`composing.isValid == false`）后再防抖。
///
/// 3. **结果是「按状态分组」而不是一锅平铺。**
///    搜索之后最常见的下一步是判断「这条还没做完吧」，分组能让这个判断
///    在一眼之内完成，而不必逐行读元信息。
class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.state,
    required this.toast,
    this.initialQuery,
    this.onClose,
  });

  final AppState state;
  final ToastCenter toast;
  final String? initialQuery;

  /// 关闭搜索。由外壳传入，因为搜索是覆盖层而不是路由页——
  /// 用 Navigator.pop 会把整个外壳弹掉。
  final VoidCallback? onClose;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _controller = TextEditingController();
  final _focus = FocusNode();

  Timer? _debounce;

  /// 每次发起查询自增。响应回来时如果已经不是最新一次，直接丢弃——
  /// 否则慢的旧请求会覆盖快的新请求，表现为「输完了还显示上一次的结果」。
  int _requestSeq = 0;

  List<Task> _results = const [];
  int _total = 0;
  bool _searching = false;
  bool _searched = false;
  String? _error;
  String? _pendingId;

  /// 只看未完成。默认开启：找一个待办时，翻到已完成的那条通常是噪音。
  bool _hideClosed = true;

  /// 标签筛选。后端 `labels` 参数是 AND 语义（要同时具备）。
  final Set<String> _labelFilter = {};

  /// 本次搜索涉及的全部标签。
  ///
  /// 必须与 [_results] 分开存：如果直接拿筛选后的结果去算候选，
  /// 选中一个标签后其余标签就会从筛选条上消失——既没法反选，
  /// 也没法再加第二个，等于把自己锁死。
  List<String> _allLabels = const [];

  /// 项目名缓存。搜索结果是跨项目的，行上必须标出来源，
  /// 否则「这条属于哪个项目」得点进去才知道。
  final Map<String, String> _projectNames = {};

  String _query = '';

  @override
  void initState() {
    super.initState();
    _loadProjectNames();
    final q = widget.initialQuery?.trim() ?? '';
    if (q.isNotEmpty) {
      _controller.text = q;
      _query = q;
      // 首帧之后再发请求：initState 里拿不到 context 派生的一切。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _run();
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    // 输入法还在组词时不发请求。等 `composing` 清空，说明用户已经
    // 选定了一个字或词，这时才是有意义的查询边界。
    final composing = _controller.value.composing;
    if (composing.isValid && !composing.isCollapsed) return;
    _schedule(value.trim());
  }

  void _schedule(String q) {
    _debounce?.cancel();
    if (q.isEmpty) {
      // 清空输入立刻回到空态，不要留着上一次结果让人误以为还有匹配。
      setState(() {
        _query = '';
        _results = const [];
        _total = 0;
        _searched = false;
        _error = null;
        _searching = false;
      });
      return;
    }
    if (q == _query && _searched) return;
    setState(() => _query = q);
    _debounce = Timer(Motion.debounce, _run);
  }

  Future<void> _run() async {
    final q = _query;
    if (q.isEmpty) return;

    final seq = ++_requestSeq;
    setState(() {
      _searching = true;
      _error = null;
    });

    try {
      final page = await widget.state.api.tasks(
        search: q,
        status: _hideClosed ? const [TaskStatus.notStarted, TaskStatus.inProgress] : const [],
        limit: 100,
      );
      if (!mounted || seq != _requestSeq) return;
      var items = page.items;
      // 先按「本次搜索的全部结果」收标签候选，再做标签筛选。
      // 顺序反了候选就会被筛窄，见 _allLabels 的注释。
      final labels = <String>{};
      for (final t in items) {
        for (final l in t.labels) {
          labels.add(l.name);
        }
      }
      if (_labelFilter.isNotEmpty) {
        items = items
            .where((t) => _labelFilter.every((name) => t.labels.any((l) => l.name == name)))
            .toList();
      }
      setState(() {
        _results = items;
        _allLabels = labels.toList()..sort();
        _total = page.total;
        _searching = false;
        _searched = true;
      });
    } on ApiException catch (e) {
      if (!mounted || seq != _requestSeq) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      setState(() {
        _searching = false;
        _searched = true;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _searching = false;
        _searched = true;
        _error = e.toString();
      });
    }
  }

  Future<void> _toggle(Task task) async {
    if (_pendingId != null) return;
    setState(() => _pendingId = task.id);
    try {
      final updated = task.status == TaskStatus.completed
          ? await widget.state.api.reopen(task.id)
          : await widget.state.api.complete(task.id);
      widget.state.bumpRevision(remindersChanged: true);
      if (!mounted) return;
      setState(() {
        _results = _results.map((t) => t.id == updated.id ? updated : t).toList();
        // 勾完之后如果「只看未完成」开着，这条就该从结果里消失，
        // 但保留它并置灰更能说明「我刚才操作的是这条」。
        // 两种都有道理，这里选择保留：搜索场景下用户往往要连勾好几条。
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    } finally {
      if (mounted) setState(() => _pendingId = null);
    }
  }

  Future<void> _pickToday(Task task) async {
    try {
      await widget.state.api.pickToday(task.id);
      widget.state.bumpRevision();
      if (mounted) widget.toast.success('已加入今天');
    } on ApiException catch (e) {
      if (!mounted) return;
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
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final pad = wide ? Space.x8 : Space.x5;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(pad, Space.x4, pad, Space.x2),
          child: Row(
            children: [
              _IconButton(
                icon: Icons.arrow_back_rounded,
                tooltip: '返回（Esc）',
                onTap: widget.onClose ?? () => Navigator.of(context).maybePop(),
              ),
              const SizedBox(width: Space.x2),
              Text('搜索', style: wide ? Type.displaySmall(c) : Type.title(c)),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(pad, Space.x2, pad, Space.x3),
          child: _SearchField(
            controller: _controller,
            focusNode: _focus,
            searching: _searching,
            autofocus: wide,
            onChanged: _onChanged,
            onSubmitted: (v) {
              _debounce?.cancel();
              _query = v.trim();
              _run();
            },
            onClear: () {
              _controller.clear();
              _onChanged('');
              _focus.requestFocus();
            },
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(pad, 0, pad, Space.x3),
          child: _FilterBar(
            hideClosed: _hideClosed,
            onToggleClosed: (v) {
              setState(() => _hideClosed = v);
              if (_query.isNotEmpty) _run();
            },
            labels: _labelFilter,
            available: _allLabels,
            onToggleLabel: (name) {
              setState(() {
                if (!_labelFilter.remove(name)) _labelFilter.add(name);
              });
              if (_query.isNotEmpty) _run();
            },
          ),
        ),
        Divider(height: 1, thickness: 1, color: c.line),
        Expanded(child: _body(c, pad)),
      ],
    );
  }

  /// 从当前结果里收集出现过的标签。
  ///
  /// 不额外请求 `/labels`：搜索结果本身已经包含了「这次搜索涉及的标签」，
  /// 用它做二次筛选比列全集更贴合当下的意图，也少一次往返。

  Widget _body(AppColors c, double pad) {
    if (_error != null) {
      return _Hint(
        icon: Icons.cloud_off_rounded,
        title: '搜索没有完成',
        body: _error!,
        action: ('重试', _run),
      );
    }
    if (_query.isEmpty) {
      // 只在有物理键盘的环境提示 Ctrl+K。手机上没有这个组合键，
      // 写出来是一条用户永远用不上的说明。
      final hasKeyboard = MediaQuery.sizeOf(context).width >= 760;
      return _Hint(
        icon: Icons.search_rounded,
        title: '搜索任务',
        body: hasKeyboard
            ? '搜标题和说明。按 Ctrl+K 可随时打开。'
            : '搜标题和说明。',
      );
    }
    if (_searching && _results.isEmpty) {
      return const Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 1.5),
        ),
      );
    }
    if (_searched && _results.isEmpty) {
      return _Hint(
        icon: Icons.search_off_rounded,
        title: '没有匹配',
        body: _hideClosed
            ? '未完成任务里没有「$_query」。关掉「只看未完成」也许能找到。'
            : '没有「$_query」。换个词试试。',
      );
    }

    final groups = _group(_results);
    return ListView(
      padding: EdgeInsets.fromLTRB(pad - Space.x2, Space.x3, pad - Space.x2, kBottomInset(context)),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.x2, 0, Space.x2, Space.x2),
          child: Text(
            _total > _results.length
                ? '找到 ${_results.length} 条，共 $_total 条匹配'
                : '找到 ${_results.length} 条',
            style: Type.tiny(c),
          ),
        ),
        for (final entry in groups.entries) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.x2, Space.x4, Space.x2, Space.x2),
            child: Row(
              children: [
                Text(entry.key, style: Type.label(c)),
                const SizedBox(width: Space.x2),
                Text('${entry.value.length}', style: Type.tiny(c).copyWith(color: c.ink4)),
                const SizedBox(width: Space.x3),
                Expanded(child: Container(height: 1, color: c.lineSoft)),
              ],
            ),
          ),
          for (var i = 0; i < entry.value.length; i++)
            TaskRow(
              onPickToday: () => _pickToday(entry.value[i]),
              key: ValueKey(entry.value[i].id),
              task: entry.value[i],
              showProject: true,
              projectLabel: _projectNames[entry.value[i].projectId],
              busy: _pendingId == entry.value[i].id,
              onOpen: () async {
                await TaskDetailPage.show(context, widget.state, widget.toast, entry.value[i].id);
                if (mounted && _query.isNotEmpty) await _run();
              },
              onToggle: () => _toggle(entry.value[i]),
            ),
        ],
      ],
    );
  }

  Future<void> _loadProjectNames() async {
    try {
      final list = await widget.state.api.projects();
      if (!mounted) return;
      setState(() {
        void walk(List<Project> nodes) {
          for (final p in nodes) {
            _projectNames[p.id] = p.name;
            walk(p.children);
          }
        }

        walk(list);
      });
    } catch (_) {
      // 拿不到项目名不影响搜索本身，行上退化为不显示项目标签。
    }
  }

  Map<String, List<Task>> _group(List<Task> items) {
    final open = <Task>[];
    final done = <Task>[];
    final other = <Task>[];
    for (final t in items) {
      switch (t.status) {
        case TaskStatus.notStarted:
        case TaskStatus.inProgress:
          open.add(t);
        case TaskStatus.completed:
          done.add(t);
        case TaskStatus.canceled:
          other.add(t);
      }
    }
    // 顺序固定：未完成在最前（这才是要找的东西），已完成次之，
    // 已取消最后。每组内部保持服务端给的相关性顺序，不重排。
    return {
      if (open.isNotEmpty) '未完成' : open,
      if (done.isNotEmpty) '已完成' : done,
      if (other.isNotEmpty) '已取消' : other,
    };
  }
}

/// 搜索输入框。
///
/// 不用 `TextField` 的默认装饰：这里的视觉是「一条底线 + 左侧放大镜」，
/// 与连接页的 `LineField` 保持同一套语言。
class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.focusNode,
    required this.searching,
    required this.autofocus,
    required this.onChanged,
    required this.onSubmitted,
    required this.onClear,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool searching;
  final bool autofocus;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Row(
      children: [
        Icon(Icons.search_rounded, size: 18, color: c.ink3),
        const SizedBox(width: Space.x3),
        Expanded(
          child: TextField(
            controller: controller,
            focusNode: focusNode,
            autofocus: autofocus,
            textInputAction: TextInputAction.search,
            onChanged: onChanged,
            onSubmitted: onSubmitted,
            style: Type.body(c).copyWith(fontSize: 17),
            cursorColor: c.ink,
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              hintText: '搜索标题或说明',
              hintStyle: Type.body(c).copyWith(color: c.ink4, fontSize: 17),
              contentPadding: const EdgeInsets.symmetric(vertical: Space.x2),
            ),
          ),
        ),
        if (searching)
          const Padding(
            padding: EdgeInsets.only(left: Space.x3),
            child: SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 1.4),
            ),
          )
        else
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (_, value, __) => value.text.isEmpty
                ? const SizedBox(width: Space.x3)
                : _IconButton(
                    icon: Icons.close_rounded,
                    tooltip: '清空',
                    onTap: onClear,
                  ),
          ),
      ],
    );
  }
}

/// 筛选条：一个开关加若干标签胶囊。
class _FilterBar extends StatelessWidget {
  const _FilterBar({
    required this.hideClosed,
    required this.onToggleClosed,
    required this.labels,
    required this.available,
    required this.onToggleLabel,
  });

  final bool hideClosed;
  final ValueChanged<bool> onToggleClosed;
  final Set<String> labels;
  final List<String> available;
  final ValueChanged<String> onToggleLabel;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Wrap(
      spacing: Space.x2,
      runSpacing: Space.x2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _Toggle(
          label: '只看未完成',
          active: hideClosed,
          onTap: () => onToggleClosed(!hideClosed),
        ),
        if (available.isNotEmpty) Container(width: 1, height: 14, color: c.line),
        for (final name in available)
          _Toggle(
            label: name,
            active: labels.contains(name),
            onTap: () => onToggleLabel(name),
          ),
      ],
    );
  }
}

class _Toggle extends StatelessWidget {
  const _Toggle({required this.label, required this.active, required this.onTap});

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: Motion.hover,
        curve: Motion.settle,
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: Space.x3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.full),
          border: Border.all(color: active ? c.ink : c.line),
          color: active ? c.ink : Colors.transparent,
        ),
        // 不给 alignment：设了它会撑满可用宽度，一排胶囊会变成竖条。
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Text(
            label,
            style: Type.tiny(c).copyWith(color: active ? c.paper : c.ink3),
          ),
        ),
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint({
    required this.icon,
    required this.title,
    required this.body,
    this.action,
  });

  final IconData icon;
  final String title;
  final String body;
  final (String, VoidCallback)? action;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.x8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 26, color: c.ink4),
            const SizedBox(height: Space.x3),
            Text(title, style: Type.title(c).copyWith(fontSize: 17)),
            const SizedBox(height: Space.x2),
            Text(
              body,
              textAlign: TextAlign.center,
              style: Type.small(c).copyWith(color: c.ink3, height: 1.6),
            ),
            if (action != null) ...[
              const SizedBox(height: Space.x4),
              TextButton(
                onPressed: action!.$2,
                style: TextButton.styleFrom(foregroundColor: c.ink),
                child: Text(action!.$1, style: Type.small(c).copyWith(color: c.ink)),
              ),
            ],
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
