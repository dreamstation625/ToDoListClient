import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/home_shell.dart';
import '../../app/toast.dart';
import '../../data/api_client.dart';
import '../../data/datetime.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';
import '../tasks/task_detail.dart';

/// 一条通知的可读模型。
///
/// 后端给的是裸 map（`notifications()` 返回 `List<Map>`），因为通知的
/// 字段会随渠道演进而它的界面只是一行字——为它建一个完整 model 不划算。
/// 但在这层转成具名类型仍然值得：界面里不该出现 `m['readAt'] as String?`
/// 这种写法，字段名拼错不会被编译器发现。
class AppNotification {
  const AppNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.resourceType,
    required this.resourceId,
    required this.channel,
    required this.read,
    required this.createdAt,
    required this.readAt,
  });

  final String id;
  final String title;
  final String body;

  /// `task` 或 `event`。后端目前只发这两种。
  final String? resourceType;
  final String? resourceId;

  /// 产生这条记录的渠道；外部渠道的通知不写这条记录。
  final String? channel;

  final bool read;
  final DateTime? createdAt;
  final DateTime? readAt;

  static AppNotification fromMap(Map<String, dynamic> m) => AppNotification(
        id: '${m['id'] ?? ''}',
        title: '${m['title'] ?? ''}',
        body: '${m['body'] ?? ''}',
        resourceType: m['resourceType'] as String?,
        resourceId: m['resourceId'] as String?,
        channel: m['channel'] as String?,
        read: m['read'] == true,
        createdAt: _parse(m['createdAt']),
        readAt: _parse(m['readAt']),
      );

  static DateTime? _parse(Object? v) =>
      v is String && v.isNotEmpty ? DateTime.tryParse(v) : null;

  /// 能否跳转。只有任务有详情页可去；日程的首版还没有独立详情。
  bool get canOpen => resourceType == 'task' && (resourceId?.isNotEmpty ?? false);
}

/// 通知中心。
///
/// 文档第 7.1 节要求「查看站内提醒、标记已读、跳转到对应任务」。
/// 这里不轮询：通知由服务端投递，客户端只在打开这一页和手动下拉时拉取，
/// 后台轮询会为了一个低频界面持续唤醒网络栈。
class NotificationsPage extends StatefulWidget {
  const NotificationsPage({
    super.key,
    required this.state,
    required this.toast,
    this.onClose,
  });

  final AppState state;
  final ToastCenter toast;
  final VoidCallback? onClose;

  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends State<NotificationsPage> {
  List<AppNotification> _items = const [];
  int _unread = 0;
  bool _loading = true;
  String? _error;
  bool _onlyUnread = false;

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
      final res = await widget.state.api.notifications();
      if (!mounted) return;
      setState(() {
        _items = res.items.map(AppNotification.fromMap).toList();
        _unread = res.unread;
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

  Future<void> _markAll() async {
    try {
      await widget.state.api.markAllRead();
      if (!mounted) return;
      final now = DateTime.now();
      setState(() {
        _unread = 0;
        _items = _items
            .map((n) => AppNotification(
                  id: n.id,
                  title: n.title,
                  body: n.body,
                  resourceType: n.resourceType,
                  resourceId: n.resourceId,
                  channel: n.channel,
                  read: true,
                  createdAt: n.createdAt,
                  readAt: n.readAt ?? now,
                ))
            .toList();
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.message);
    }
  }

  Future<void> _markOne(AppNotification n) async {
    if (n.read) return;
    try {
      final res = await widget.state.api.markNotificationRead(n.id);
      if (!mounted) return;
      // 用服务端回的那一条覆盖本地，而不是自己拼一个「已读」的副本：
      // readAt 由服务端盖章，本地时间只是最后一次猜。
      final fromServer = res.$1.isEmpty ? null : AppNotification.fromMap(res.$1);
      setState(() {
        _unread = res.$2;
        _items = _items.map((x) {
          if (x.id != n.id) return x;
          return fromServer ?? x;
        }).toList();
      });
    } catch (_) {
      // 标已读失败不打断阅读：下次进入这一页会重新拉取真实状态。
    }
  }

  Future<void> _open(AppNotification n) async {
    if (!n.canOpen) return;
    await _markOne(n);
    if (!mounted) return;
    await TaskDetailSheet.show(context, widget.state, widget.toast, n.resourceId!);
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final width = MediaQuery.sizeOf(context).width;
    final pad = width >= 760 ? Space.x8 : Space.x5;

    final visible = _onlyUnread ? _items.where((n) => !n.read).toList() : _items;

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
              Text('通知', style: width >= 760 ? Type.displaySmall(c) : Type.title(c)),
              if (_unread > 0) ...[
                const SizedBox(width: Space.x3),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: Space.x2, vertical: 2),
                  decoration: BoxDecoration(
                    color: c.accent,
                    borderRadius: BorderRadius.circular(Radii.full),
                  ),
                  child: Text(
                    '$_unread',
                    style: Type.tiny(c).copyWith(color: c.paper, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(pad, Space.x2, pad, Space.x3),
          child: Row(
            children: [
              _Chip(
                label: '只看未读',
                active: _onlyUnread,
                onTap: () => setState(() => _onlyUnread = !_onlyUnread),
              ),
              const Spacer(),
              if (_unread > 0)
                TextButton(
                  onPressed: _markAll,
                  style: TextButton.styleFrom(
                    foregroundColor: c.ink2,
                    padding: const EdgeInsets.symmetric(horizontal: Space.x2),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text('全部已读', style: Type.small(c).copyWith(color: c.ink2)),
                ),
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: c.line),
        Expanded(child: _body(c, pad, visible)),
      ],
    );
  }

  Widget _body(AppColors c, double pad, List<AppNotification> visible) {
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
      return _CenterHint(
        icon: Icons.cloud_off_rounded,
        title: '通知没有加载出来',
        body: _error!,
        action: ('重试', _load),
      );
    }
    if (visible.isEmpty) {
      return _CenterHint(
        icon: Icons.notifications_none_rounded,
        title: _onlyUnread ? '没有未读通知' : '没有通知',
        body: _onlyUnread
            ? '都读过了。关掉「只看未读」可看全部。'
            : '提醒触发后会出现在这里。',
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      color: c.ink,
      backgroundColor: c.surface,
      child: ListView.separated(
        padding: EdgeInsets.fromLTRB(pad, Space.x2, pad, kBottomInset(context)),
        itemCount: visible.length,
        separatorBuilder: (_, __) => Divider(height: 1, thickness: 1, color: c.lineSoft),
        itemBuilder: (_, i) => _NotificationRow(
          item: visible[i],
          onTap: () => _open(visible[i]),
        ),
      ),
    );
  }
}

class _NotificationRow extends StatefulWidget {
  const _NotificationRow({required this.item, required this.onTap});

  final AppNotification item;
  final VoidCallback onTap;

  @override
  State<_NotificationRow> createState() => _NotificationRowState();
}

class _NotificationRowState extends State<_NotificationRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final n = widget.item;

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: n.canOpen ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: Motion.hover,
          curve: Motion.settle,
          color: _hover && n.canOpen ? c.paperSunk : Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: Space.x2, vertical: Space.x3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 未读用一个实心点，不用加粗整行：加粗会让长标题折行时的
              // 行高变化跳一下，而点不会影响布局。
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: SizedBox(
                  width: 6,
                  height: 6,
                  child: n.read
                      ? const SizedBox.shrink()
                      : DecoratedBox(
                          decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
                        ),
                ),
              ),
              const SizedBox(width: Space.x3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      n.title.isEmpty ? '提醒' : n.title,
                      style: Type.body(c).copyWith(
                        color: n.read ? c.ink2 : c.ink,
                        fontWeight: n.read ? FontWeight.w400 : FontWeight.w600,
                      ),
                    ),
                    if (n.body.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        n.body,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Type.small(c).copyWith(color: c.ink3, height: 1.5),
                      ),
                    ],
                    const SizedBox(height: Space.x2),
                    Row(
                      children: [
                        Text(_when(n.createdAt), style: Type.tiny(c).copyWith(color: c.ink4)),
                        if (n.channel != null && n.channel!.isNotEmpty) ...[
                          const SizedBox(width: Space.x2),
                          Text('·', style: Type.tiny(c).copyWith(color: c.ink4)),
                          const SizedBox(width: Space.x2),
                          Text(
                            _channelName(n.channel!),
                            style: Type.tiny(c).copyWith(color: c.ink4),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              if (n.canOpen)
                AnimatedOpacity(
                  opacity: _hover ? 1 : 0,
                  duration: Motion.hover,
                  child: Padding(
                    padding: const EdgeInsets.only(left: Space.x2, top: 2),
                    child: Icon(Icons.arrow_outward_rounded, size: 15, color: c.ink4),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 相对时间。超过一周就显示日期——「7 天前」再往下数就没意义了。
  static String _when(DateTime? t) {
    if (t == null) return '';
    final local = t.toLocal();
    final diff = DateTime.now().difference(local);
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
    if (diff.inHours < 24) return '${diff.inHours} 小时前';
    if (diff.inDays < 7) return '${diff.inDays} 天前';
    return shortDate(isoDate(local));
  }

  /// 渠道的中文名。
  ///
  /// 后端实际发的是 `inapp`（不是 `inbox`），曾因只映射了 `inbox`
  /// 导致通知行上直接露出英文 `inapp`。未知值统一显示「其他渠道」，
  /// 不再把协议字面量漏给用户——接口加新渠道时界面也不该出现英文串。
  static String _channelName(String wire) => switch (wire) {
        'email' => '邮件',
        'dingtalk' => '钉钉',
        'feishu' => '飞书',
        'webhook' => 'Webhook',
        'inapp' || 'inbox' => '站内',
        'webpush' => '浏览器推送',
        _ => '其他渠道',
      };
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.active, required this.onTap});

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

class _CenterHint extends StatelessWidget {
  const _CenterHint({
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
