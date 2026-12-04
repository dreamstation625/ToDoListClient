import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_state.dart';
import '../../app/toast.dart';
import '../../data/api_client.dart';
import '../../data/models.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';

/// 任务附件区。
///
/// 挂在任务详情里，负责列出、上传、下载和移除。
///
/// 三个设计决定：
///
/// 1. **上传入口是一个按钮，不是拖放区。** 桌面拖放很自然，但三端共用
///    一套界面，手机上「拖」不存在。按钮在三端语义一致，桌面用户也不会
///    损失什么——他们点按钮一样快。
/// 2. **预览状态必须显示出来。** 后端对 Office 文件是异步转换的，
///    `pending` 阶段点预览只会失败。把状态写在行上，用户就不会把
///    「还在转换」当成「功能坏了」。
/// 3. **删除前先问引用。** 正文里还引用着这个附件时服务端返回 409，
///    这里要能说清「还有几处引用」，而不是笼统报「冲突」。
class AttachmentSection extends StatefulWidget {
  const AttachmentSection({
    super.key,
    required this.state,
    required this.toast,
    required this.taskId,
    this.onChanged,
  });

  final AppState state;
  final ToastCenter toast;
  final String taskId;

  /// 附件数量变化时通知详情页，让它知道有未保存的状态变化。
  final VoidCallback? onChanged;

  @override
  State<AttachmentSection> createState() => _AttachmentSectionState();
}

class _AttachmentSectionState extends State<AttachmentSection> {
  List<Attachment> _items = const [];
  bool _loading = true;
  String? _error;
  bool _uploading = false;
  String? _busyId;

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
      final list = await widget.state.api.attachments(widget.taskId);
      if (!mounted) return;
      setState(() {
        _items = list;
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

  /// 从系统文件选择器挑一个文件上传。
  ///
  /// 用 `pickFiles` 返回的 `XFile` 读字节，不依赖本地路径：Android 上
  /// content:// 拿不到真实路径，Windows 上临时文件还要自己清理。
  /// 走 `readAsBytes()` 三端一致。
  Future<void> _pickAndUpload() async {
    if (_uploading) return;
    const limitBytes = 32 * 1024 * 1024;
    List<PlatformFile> picked;
    try {
      picked = await FilePicker.pickFiles();
    } on PlatformException catch (e) {
      widget.toast.error('打不开文件选择器：${e.message ?? e.code}');
      return;
    }
    if (picked.isEmpty) return;

    final file = picked.first;
    final Uint8List bytes;
    try {
      bytes = await file.xFile.readAsBytes();
    } catch (e) {
      widget.toast.error('读不到文件内容');
      return;
    }
    if (bytes.isEmpty) {
      widget.toast.show('这个文件是空的');
      return;
    }
    if (bytes.length > limitBytes) {
      widget.toast.error('文件超过 32 MB，请先压缩');
      return;
    }
    await _upload(file.name, bytes);
  }

  /// 上传一段文本作为 `.md` 附件。
  ///
  /// 保留这个入口是因为它有用：从别处复制一段内容存成附件，比先存成
  /// 文件再选文件快。两个入口并存，按钮文案各自说清来源。
  Future<void> _uploadFromClipboard() async {
    if (_uploading) return;
    final text = await Clipboard.getData(Clipboard.kTextPlain);
    final content = text?.text;
    if (content == null || content.trim().isEmpty) {
      widget.toast.show('剪贴板里没有文本');
      return;
    }
    final stamp = DateTime.now();
    final name = '剪贴板-'
        '${stamp.year}${stamp.month.toString().padLeft(2, '0')}'
        '${stamp.day.toString().padLeft(2, '0')}-'
        '${stamp.hour.toString().padLeft(2, '0')}'
        '${stamp.minute.toString().padLeft(2, '0')}.md';
    await _upload(name, content.codeUnits);
  }

  Future<void> _upload(String filename, List<int> bytes) async {
    setState(() => _uploading = true);
    try {
      final created = await widget.state.api.uploadAttachment(
        widget.taskId,
        filename: filename,
        bytes: bytes,
      );
      if (!mounted) return;
      setState(() {
        _items = [..._items, created];
        _uploading = false;
      });
      widget.onChanged?.call();
      widget.toast.show('已上传 ${created.name}');
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      setState(() => _uploading = false);
      // 413 单独给一句：它不是「出错了」，是「文件太大」。
      widget.toast.error(
        e.status == 413 ? '文件超过实例的上传上限' : e.message,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _uploading = false);
      widget.toast.error(e.toString());
    }
  }

  Future<void> _delete(Attachment a, {bool force = false}) async {
    setState(() => _busyId = a.id);
    try {
      await widget.state.api.deleteAttachment(a.id, force: force);
      if (!mounted) return;
      setState(() {
        _items = _items.where((x) => x.id != a.id).toList();
        _busyId = null;
      });
      widget.onChanged?.call();
      widget.toast.show('已移除 ${a.name}');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _busyId = null);
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      // 409 = 正文还引用着它。说清引用处数，再问一次。
      if (e.status == 409) {
        final count = e.fields?['references'];
        final ok = await _confirmForce(count);
        if (ok) await _delete(a, force: true);
        return;
      }
      widget.toast.error(e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busyId = null);
      widget.toast.error(e.toString());
    }
  }

  Future<bool> _confirmForce(String? count) async {
    final n = int.tryParse(count ?? '') ?? 0;
    final c = AppTheme.of(context).colors;
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: c.surface,
        title: Text('正文还在引用它', style: Type.title(c).copyWith(fontSize: 17)),
        content: Text(
          n > 0
              ? '说明里还有 $n 处引用它。移除后这些引用会失效。'
              : '说明里还引用着它。移除后引用会失效。',
          style: Type.small(c).copyWith(color: c.ink2, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('保留', style: Type.small(c).copyWith(color: c.ink2)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('仍然移除', style: Type.small(c).copyWith(color: c.danger)),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('附件', style: Type.label(c)),
            if (_items.isNotEmpty) ...[
              const SizedBox(width: Space.x2),
              Text('${_items.length}', style: Type.tiny(c).copyWith(color: c.ink4)),
            ],
            const Spacer(),
            if (_uploading)
              Row(
                children: [
                  const SizedBox(
                    width: 11,
                    height: 11,
                    child: CircularProgressIndicator(strokeWidth: 1.4),
                  ),
                  const SizedBox(width: Space.x2),
                  Text('上传中', style: Type.tiny(c).copyWith(color: c.ink3)),
                ],
              )
            else
              Row(
                children: [
                  _LinkButton(
                    label: '添加文件',
                    icon: Icons.attach_file_rounded,
                    onTap: _pickAndUpload,
                  ),
                  const SizedBox(width: Space.x3),
                  _LinkButton(
                    label: '存入剪贴板内容',
                    icon: Icons.content_paste_rounded,
                    onTap: _uploadFromClipboard,
                  ),
                ],
              ),
          ],
        ),
        if (_loading)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.x3),
            child: Text('读取附件…', style: Type.tiny(c).copyWith(color: c.ink4)),
          )
        else if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.x2),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _error!,
                    style: Type.tiny(c).copyWith(color: c.danger),
                  ),
                ),
                _LinkButton(label: '重试', onTap: _load),
              ],
            ),
          )
        else if (_items.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: Space.x2),
            child: Text(
              '还没有附件。',
              style: Type.tiny(c).copyWith(color: c.ink4, height: 1.5),
            ),
          )
        else
          for (final a in _items)
            _AttachmentRow(
              item: a,
              busy: _busyId == a.id,
              api: widget.state.api,
              onDelete: () => _delete(a),
              onCopyLink: () {
                Clipboard.setData(
                  ClipboardData(text: widget.state.api.absoluteUrl(a.url)),
                );
                widget.toast.show('链接已复制');
              },
            ),
      ],
    );
  }
}

class _AttachmentRow extends StatefulWidget {
  const _AttachmentRow({
    required this.item,
    required this.busy,
    required this.api,
    required this.onDelete,
    required this.onCopyLink,
  });

  final Attachment item;
  final bool busy;
  final dynamic api;
  final VoidCallback onDelete;
  final VoidCallback onCopyLink;

  @override
  State<_AttachmentRow> createState() => _AttachmentRowState();
}

class _AttachmentRowState extends State<_AttachmentRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final a = widget.item;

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
            Icon(_iconFor(a), size: 16, color: c.ink3),
            const SizedBox(width: Space.x3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    a.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Type.small(c).copyWith(color: c.ink2),
                  ),
                  const SizedBox(height: 1),
                  Row(
                    children: [
                      Text(a.sizeLabel, style: Type.tiny(c).copyWith(color: c.ink4)),
                      const SizedBox(width: Space.x2),
                      Text('·', style: Type.tiny(c).copyWith(color: c.ink4)),
                      const SizedBox(width: Space.x2),
                      // 预览状态：只有 ready 是绿的，其余都是灰的。
                      // 不给 pending 用强调色——它只是「还没好」，
                      // 不是需要用户处理的状态。
                      Text(
                        a.previewState.label,
                        style: Type.tiny(c).copyWith(
                          color: a.canPreview ? c.ok : c.ink4,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (widget.busy)
              const Padding(
                padding: EdgeInsets.only(right: Space.x2),
                child: SizedBox(
                  width: 11,
                  height: 11,
                  child: CircularProgressIndicator(strokeWidth: 1.4),
                ),
              )
            else
              AnimatedOpacity(
                opacity: _hover ? 1 : 0.55,
                duration: Motion.hover,
                child: Row(
                  children: [
                    _MiniAction(
                      icon: Icons.link_rounded,
                      tooltip: '复制链接',
                      onTap: widget.onCopyLink,
                    ),
                    _MiniAction(
                      icon: Icons.delete_outline_rounded,
                      tooltip: '移除',
                      danger: true,
                      onTap: widget.onDelete,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  static IconData _iconFor(Attachment a) {
    if (a.isImage) return Icons.image_outlined;
    final t = a.mediaType;
    if (t.contains('pdf')) return Icons.picture_as_pdf_outlined;
    if (t.startsWith('audio/')) return Icons.audiotrack_rounded;
    if (t.startsWith('video/')) return Icons.videocam_outlined;
    if (t.contains('zip') || t.contains('compressed')) return Icons.folder_zip_outlined;
    if (t.contains('spreadsheet') || t.contains('excel')) return Icons.table_chart_outlined;
    if (t.contains('presentation') || t.contains('powerpoint')) return Icons.slideshow_outlined;
    if (t.contains('word') || t.contains('document')) return Icons.description_outlined;
    return Icons.insert_drive_file_outlined;
  }
}

class _MiniAction extends StatelessWidget {
  const _MiniAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: 28,
          height: 28,
          child: Icon(icon, size: 15, color: danger ? c.danger : c.ink3),
        ),
      ),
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
              const SizedBox(width: Space.x1),
            ],
            Text(label, style: Type.tiny(c).copyWith(color: c.ink2)),
          ],
        ),
      ),
    );
  }
}
