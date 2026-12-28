import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:wysiwyg_markdown_editor/wysiwyg_markdown_editor.dart';

import '../../app/app_state.dart';
import '../../app/toast.dart';
import '../../data/api_client.dart';
import '../../design/app_theme.dart';
import '../../design/tokens.dart';

/// 任务「说明」的 Markdown 编辑器。
///
/// 与 Web 端的 Vditor 编辑器对齐，但保持同一份 Markdown 源码进出：
///   - 「所见即所得」：Typora 式行内渲染，标题/加粗/列表/任务框/引用/
///     代码/表格按结果绘制，Markdown 标记只在光标所在行显形；
///   - 「源码 / 预览」：左侧源码（带语法着色），右侧实时渲染预览，
///     窄屏改为上下分栏。
///
/// 三种关键取舍：
///
/// 1. **正文里图片用 `attachment://<id>`**，与 Web 完全一致。上传走任务
///    附件接口，插入 `![名称](attachment://<id>)`；预览时由
///    [AppState.api] 带着会话凭据取回字节再用 `Image.memory` 渲染，
///    不把图片本身塞进正文，也不依赖系统浏览器里的 Cookie。
///
/// 2. **文档模型就是 Markdown 字符串**。不转成富文本 Delta，避免
///    「Web 存进去的表格/任务列表，在客户端编辑一次就被改写成别的」
///    这类往返丢格式的问题。
///
/// 3. **上传只把图片插入正文**，其它文件只进附件区（与 Web 一致）——
///    在说明里插一行普通文件的链接反而碍眼。
class TaskMarkdownEditor extends StatefulWidget {
  const TaskMarkdownEditor({
    super.key,
    required this.state,
    required this.toast,
    required this.taskId,
    required this.controller,
    this.onChanged,
    this.onAttachmentUploaded,
    this.hintText = '写点什么…',
  });

  final AppState state;
  final ToastCenter toast;
  final String taskId;
  final MarkdownEditorController controller;

  /// 正文变动（含工具栏命令与插图）。任务详情靠它重算「未保存」。
  final VoidCallback? onChanged;

  /// 上传或插入附件后通知外层刷新附件列表。
  final VoidCallback? onAttachmentUploaded;

  final String hintText;

  @override
  State<TaskMarkdownEditor> createState() => _TaskMarkdownEditorState();
}

enum _EditorMode { wysiwyg, split }

class _TaskMarkdownEditorState extends State<TaskMarkdownEditor> {
  _EditorMode _mode = _EditorMode.wysiwyg;
  bool _uploading = false;
  final FocusNode _focusNode = FocusNode();

  /// 上一次向父级上报的正文。控制器的通知既包含文字变化也包含选区变化，
  /// 不去重的话每次移动光标都会让整个详情页重建。
  late String _lastText;

  /// 附件图片字节的解析缓存。键是附件 id；失败的 Future 也缓存住，
  /// 避免每次重建都重新打一次必然失败的请求。
  final Map<String, Future<Uint8List>> _imageCache = <String, Future<Uint8List>>{};

  @override
  void initState() {
    super.initState();
    _lastText = widget.controller.text;
  }

  @override
  void didUpdateWidget(TaskMarkdownEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _lastText = widget.controller.text;
    }
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  void _onEditorChanged(String text) {
    if (text == _lastText) return;
    _lastText = text;
    widget.onChanged?.call();
  }

  bool get _wide => MediaQuery.sizeOf(context).width >= 640;

  double get _editorHeight {
    if (_mode == _EditorMode.wysiwyg) return 320;
    return _wide ? 400 : 480;
  }

  void _setMode(_EditorMode mode) {
    if (mode == _mode) return;
    setState(() => _mode = mode);
  }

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
    } catch (_) {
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

  Future<void> _upload(String filename, List<int> bytes) async {
    if (_uploading) return;
    setState(() => _uploading = true);
    try {
      final created = await widget.state.api.uploadAttachment(
        widget.taskId,
        filename: filename,
        bytes: bytes,
      );
      if (!mounted) return;
      widget.onAttachmentUploaded?.call();
      if (created.isImage) {
        // 前后各留一个换行，保证图片独占一行；这是 Markdown 块级图片
        // 能被预览解析成独立块的最稳妥写法。
        final snippet = '\n![${created.name}](${attachmentRef(created.id)})\n';
        widget.controller.insertText(snippet);
        widget.onChanged?.call();
      }
      widget.toast.success('已上传 ${created.name}');
      _focusNode.requestFocus();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.state.handleUnauthorized();
        return;
      }
      widget.toast.error(e.status == 413 ? '文件超过实例的上传上限' : e.message);
    } catch (e) {
      if (!mounted) return;
      widget.toast.error('上传失败：$e');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  /// 插入链接。选中文字时作为链接文字；没选中则弹框里填。
  Future<void> _insertLink() async {
    final c = AppTheme.of(context).colors;
    final sel = widget.controller.selection;
    final hasSelection = sel.isValid && !sel.isCollapsed;
    final selected = hasSelection
        ? widget.controller.text.substring(sel.start, sel.end)
        : '';
    final urlCtrl = TextEditingController();
    final textCtrl = TextEditingController(text: selected);

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: c.surface,
        title: Text('插入链接', style: Type.title(c)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: textCtrl,
              autofocus: selected.isEmpty,
              style: Type.body(c),
              decoration: _dialogDeco(c, '链接文字（可选）'),
            ),
            const SizedBox(height: Space.x3),
            TextField(
              controller: urlCtrl,
              autofocus: selected.isNotEmpty,
              style: Type.body(c),
              keyboardType: TextInputType.url,
              decoration: _dialogDeco(c, 'https://'),
              onSubmitted: (_) => Navigator.of(ctx).pop(true),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('取消', style: Type.small(c)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('插入', style: Type.small(c).copyWith(color: c.ink)),
          ),
        ],
      ),
    );
    final url = urlCtrl.text.trim();
    final label = textCtrl.text.trim();
    urlCtrl.dispose();
    textCtrl.dispose();
    if (ok != true || url.isEmpty || !mounted) return;

    final caret = widget.controller.selection.isValid
        ? widget.controller.selection.start
        : widget.controller.text.length;
    final range = hasSelection
        ? TextRange(start: sel.start, end: sel.end)
        : TextRange(start: caret, end: caret);
    final md = '[${label.isEmpty ? url : label}]($url)';
    widget.controller.replaceSource(
      range,
      replacement: md,
      selection: TextSelection.collapsed(offset: range.start + md.length),
    );
    widget.onChanged?.call();
    _focusNode.requestFocus();
  }

  InputDecoration _dialogDeco(AppColors c, String hint) => InputDecoration(
        hintText: hint,
        hintStyle: Type.body(c).copyWith(color: c.ink4),
        enabledBorder:
            UnderlineInputBorder(borderSide: BorderSide(color: c.line)),
        focusedBorder:
            UnderlineInputBorder(borderSide: BorderSide(color: c.ink)),
      );

  MarkdownEditorTheme _theme(AppColors c) {
    final body = Type.body(c).copyWith(color: c.ink, height: 1.7);
    TextStyle serif(double size) => body.copyWith(
          fontFamily: Type.display,
          fontFamilyFallback: Type.displayFallback,
          fontSize: size,
          height: 1.3,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.2,
        );
    return MarkdownEditorTheme(
      body: body,
      heading1: serif(22),
      heading2: serif(19),
      heading3: serif(17),
      heading4: serif(15.5),
      heading5: body.copyWith(fontWeight: FontWeight.w600, fontSize: 15),
      heading6: body.copyWith(fontWeight: FontWeight.w600, fontSize: 14),
      strong: const TextStyle(fontWeight: FontWeight.w700),
      emphasis: const TextStyle(fontStyle: FontStyle.italic),
      strikethrough: TextStyle(
        decoration: TextDecoration.lineThrough,
        decorationColor: c.ink4,
        color: c.ink3,
      ),
      code: TextStyle(
        fontFamily: 'monospace',
        fontSize: 13,
        backgroundColor: c.paperSunk,
        color: c.ink,
      ),
      codeBlock: TextStyle(
        fontFamily: 'monospace',
        fontSize: 13,
        height: 1.5,
        color: c.ink,
      ),
      quote: body.copyWith(color: c.ink2),
      link: TextStyle(
        color: c.accent,
        decoration: TextDecoration.underline,
        decorationColor: c.accent.withValues(alpha: 0.4),
      ),
      linkUrl: TextStyle(color: c.ink4),
      marker: TextStyle(color: c.ink4),
      listMarker: TextStyle(color: c.ink3, fontWeight: FontWeight.w600),
      checkbox: TextStyle(color: c.ink3),
      hint: Type.body(c).copyWith(color: c.ink4),
      codeBlockColor: c.paperSunk,
      quoteColor: c.paperSunk,
      quoteBarColor: c.lineStrong,
      horizontalRuleColor: c.line,
      selectionColor: c.accent.withValues(alpha: 0.22),
      cursorColor: c.ink,
      hintColor: c.ink4,
      padding: const EdgeInsets.all(Space.x3),
      blockSpacing: 8,
      // 所见即所得模式折叠标记；源码/预览模式把标记显示出来，
      // 让左栏读起来就是一份源码而不是第二份预览。
      markerVisibility: _mode == _EditorMode.split
          ? MarkdownMarkerVisibility.visible
          : MarkdownMarkerVisibility.hiddenExceptActiveLine,
    );
  }

  /// 自定义工具栏。与 Web 截图的顺序一致：
  /// 标题、加粗、斜体、删除线 ｜ 无序、有序、任务 ｜ 引用、代码、表格、
  /// 链接、上传。
  List<MarkdownToolbarItem> _toolbarItems() {
    return <MarkdownToolbarItem>[
      MarkdownToolbarItem(
        command: const HeadingCommand(1),
        id: 'heading-menu',
        builder: (context, state) => _HeadingButton(state: state),
      ),
      const MarkdownToolbarItem(
        command: BoldCommand(),
        icon: Icons.format_bold,
        tooltip: '加粗',
      ),
      const MarkdownToolbarItem(
        command: ItalicCommand(),
        icon: Icons.format_italic,
        tooltip: '斜体',
      ),
      const MarkdownToolbarItem(
        command: StrikethroughCommand(),
        icon: Icons.format_strikethrough,
        tooltip: '删除线',
      ),
      const MarkdownToolbarItem.separator(),
      const MarkdownToolbarItem(
        command: BulletListCommand(),
        icon: Icons.format_list_bulleted,
        tooltip: '无序列表',
      ),
      const MarkdownToolbarItem(
        command: OrderedListCommand(),
        icon: Icons.format_list_numbered,
        tooltip: '有序列表',
      ),
      const MarkdownToolbarItem(
        command: TaskListCommand(),
        icon: Icons.checklist_rounded,
        tooltip: '任务列表',
      ),
      const MarkdownToolbarItem.separator(),
      const MarkdownToolbarItem(
        command: BlockquoteCommand(),
        icon: Icons.format_quote,
        tooltip: '引用',
      ),
      const MarkdownToolbarItem(
        command: CodeBlockCommand(),
        icon: Icons.code_rounded,
        tooltip: '代码块',
      ),
      const MarkdownToolbarItem(
        command: TableCommand(),
        icon: Icons.table_chart_outlined,
        tooltip: '表格',
      ),
      MarkdownToolbarItem(
        id: 'link',
        builder: (context, state) => _ToolbarIcon(
          icon: Icons.link_rounded,
          tooltip: '链接',
          onTap: _insertLink,
        ),
      ),
      MarkdownToolbarItem(
        id: 'upload',
        builder: (context, state) => _uploading
            ? const _ToolbarBusy()
            : _ToolbarIcon(
                icon: Icons.cloud_upload_outlined,
                tooltip: '上传图片/文件',
                onTap: _pickAndUpload,
              ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final dir = _mode == _EditorMode.split
        ? (_wide ? Axis.horizontal : Axis.vertical)
        : Axis.horizontal;
    final toolbarTheme = MarkdownToolbarTheme(
      backgroundColor: c.paperSunk,
      foregroundColor: c.ink3,
      activeColor: c.accent,
      disabledColor: c.ink4.withValues(alpha: 0.5),
      separatorColor: c.line,
      padding: const EdgeInsets.symmetric(horizontal: Space.x2, vertical: 2),
      spacing: 0,
      iconSize: 18,
      borderRadius: Radii.xs,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _ModeTabs(mode: _mode, onSelect: _setMode),
            if (_uploading) ...[
              const SizedBox(width: Space.x2),
              Text('上传中…', style: Type.tiny(c).copyWith(color: c.ink4)),
            ],
          ],
        ),
        const SizedBox(height: Space.x2),
        Container(
          height: _editorHeight,
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(Radii.sm),
            border: Border.all(color: c.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: MarkdownEditor(
            controller: widget.controller,
            mode: _mode == _EditorMode.wysiwyg
                ? MarkdownEditorMode.wysiwyg
                : MarkdownEditorMode.split,
            focusNode: _focusNode,
            onChanged: _onEditorChanged,
            hintText: widget.hintText,
            theme: _theme(c).copyWith(
              previewStyleSheet: MarkdownStyleSheet(
                tableHeadCellsDecoration: BoxDecoration(color: c.paperSunk),
                checkbox: const TextStyle(fontSize: 15),
              ),
            ),
            toolbar: MarkdownToolbarConfig(
              items: _toolbarItems(),
              theme: toolbarTheme,
            ),
            splitDirection: dir,
            splitRatio: _wide ? 0.5 : 0.52,
            onTapLink: (context, text, href, title) {
              if (href == null || href.isEmpty) return;
              final uri = Uri.tryParse(href);
              if (uri == null) return;
              if (uri.scheme == 'http' ||
                  uri.scheme == 'https' ||
                  uri.scheme == 'mailto') {
                launchUrl(uri, mode: LaunchMode.externalApplication);
              }
            },
            builders: MarkdownEditorBuilders(
              imageBuilder: (context, image) => _MarkdownImage(
                state: widget.state,
                cache: _imageCache,
                image: image,
              ),
              checkboxBuilder: (context, value) => Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Icon(
                  value
                      ? Icons.check_box_rounded
                      : Icons.check_box_outline_blank_rounded,
                  size: 16,
                  color: value ? c.ink3 : c.ink4,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 「所见即所得 / 源码 · 预览」分段切换（对齐 Web 的分段控件）。
class _ModeTabs extends StatelessWidget {
  const _ModeTabs({required this.mode, required this.onSelect});

  final _EditorMode mode;
  final ValueChanged<_EditorMode> onSelect;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    Widget tab(String label, _EditorMode value) {
      final on = mode == value;
      return GestureDetector(
        onTap: () => onSelect(value),
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: Motion.hover,
          curve: Motion.settle,
          padding: const EdgeInsets.symmetric(horizontal: Space.x3, vertical: 5),
          decoration: BoxDecoration(
            color: on ? c.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.xs),
            border: on ? Border.all(color: c.line) : null,
          ),
          child: Text(
            label,
            style: Type.tiny(c).copyWith(
              color: on ? c.ink : c.ink3,
              fontWeight: on ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: c.paperSunk,
        borderRadius: BorderRadius.circular(Radii.sm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          tab('所见即所得', _EditorMode.wysiwyg),
          tab('源码 / 预览', _EditorMode.split),
        ],
      ),
    );
  }
}

class _ToolbarIcon extends StatelessWidget {
  const _ToolbarIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return IconButton(
      onPressed: onTap,
      tooltip: tooltip,
      iconSize: 18,
      visualDensity: VisualDensity.compact,
      style: IconButton.styleFrom(
        foregroundColor: c.ink3,
        disabledForegroundColor: c.ink4.withValues(alpha: 0.5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Radii.xs),
        ),
      ),
      icon: Icon(icon, size: 18),
    );
  }
}

class _ToolbarBusy extends StatelessWidget {
  const _ToolbarBusy();

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Center(
        child: SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 1.6, color: c.ink3),
        ),
      ),
    );
  }
}

/// 标题下拉：正文 / H1–H6。标签用中文，和界面其它文案一致。
class _HeadingButton extends StatelessWidget {
  const _HeadingButton({required this.state});

  final MarkdownToolbarItemState state;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final ctx = state.context;
    final level = ctx.line.headingLevel;
    final items = <(String, MarkdownCommand)>[
      ('正文', const ParagraphCommand()),
      ('标题 1', const HeadingCommand(1)),
      ('标题 2', const HeadingCommand(2)),
      ('标题 3', const HeadingCommand(3)),
      ('标题 4', const HeadingCommand(4)),
      ('标题 5', const HeadingCommand(5)),
      ('标题 6', const HeadingCommand(6)),
    ];
    return PopupMenuButton<MarkdownCommand>(
      tooltip: '标题',
      padding: EdgeInsets.zero,
      onSelected: (cmd) {
        cmd.execute(ctx);
      },
      itemBuilder: (_) => [
        for (final it in items)
          PopupMenuItem(
            value: it.$2,
            height: 34,
            child: Text(it.$1, style: Type.small(c).copyWith(color: c.ink2)),
          ),
      ],
      icon: Icon(
        Icons.title_rounded,
        size: 18,
        color: level > 0 ? c.accent : c.ink3,
      ),
    );
  }
}

/// 预览里的图片：`attachment://<id>` 走鉴权接口取字节；http(s) 直接加载。
class _MarkdownImage extends StatelessWidget {
  const _MarkdownImage({
    required this.state,
    required this.cache,
    required this.image,
  });

  final AppState state;
  final Map<String, Future<Uint8List>> cache;
  final MarkdownImageContext image;

  static String? attachmentIdOf(Uri uri) {
    if (uri.scheme == 'attachment') {
      if (uri.host.isNotEmpty) return uri.host;
      if (uri.pathSegments.isNotEmpty) return uri.pathSegments.first;
      return null;
    }
    // 兼容历史正文里被写成本实例绝对路径的引用。
    if (uri.path.startsWith('/api/v1/attachments/')) {
      final segs = uri.pathSegments;
      if (segs.length >= 4) return segs[3];
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final id = attachmentIdOf(image.uri);
    if (id != null) {
      final future = cache.putIfAbsent(
        id,
        () => state.api
            .downloadAttachment(id)
            .then((bytes) => Uint8List.fromList(bytes)),
      );
      return FutureBuilder<Uint8List>(
        future: future,
        builder: (context, snap) {
          if (snap.hasError) {
            return _ImageHint(
              c: c,
              icon: Icons.broken_image_outlined,
              label: image.alt?.isNotEmpty == true
                  ? '${image.alt}（无法加载，附件可能已删除）'
                  : '图片无法加载（附件可能已删除）',
            );
          }
          if (!snap.hasData) {
            return _ImageHint(
              c: c,
              icon: Icons.image_outlined,
              label: image.alt?.isNotEmpty == true ? image.alt! : '图片加载中…',
              loading: true,
            );
          }
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.x2),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 360),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(Radii.xs),
                child: Image.memory(
                  snap.data!,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => _ImageHint(
                    c: c,
                    icon: Icons.broken_image_outlined,
                    label: '图片无法解码',
                  ),
                ),
              ),
            ),
          );
        },
      );
    }

    if (image.uri.scheme == 'http' || image.uri.scheme == 'https') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.x2),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 360),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(Radii.xs),
            child: Image.network(
              image.uri.toString(),
              fit: BoxFit.contain,
              loadingBuilder: (context, child, progress) {
                if (progress == null) return child;
                return _ImageHint(
                  c: c,
                  icon: Icons.image_outlined,
                  label: image.alt?.isNotEmpty == true ? image.alt! : '图片加载中…',
                  loading: true,
                );
              },
              errorBuilder: (_, __, ___) => _ImageHint(
                c: c,
                icon: Icons.broken_image_outlined,
                label: image.alt?.isNotEmpty == true
                    ? '${image.alt}（无法加载）'
                    : '图片无法加载',
              ),
            ),
          ),
        ),
      );
    }

    return _ImageHint(
      c: c,
      icon: Icons.image_outlined,
      label: image.alt?.isNotEmpty == true ? image.alt! : '无法显示的图片地址',
    );
  }
}

class _ImageHint extends StatelessWidget {
  const _ImageHint({
    required this.c,
    required this.icon,
    required this.label,
    this.loading = false,
  });

  final AppColors c;
  final IconData icon;
  final String label;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: Space.x1),
      padding: const EdgeInsets.symmetric(horizontal: Space.x3, vertical: Space.x2),
      decoration: BoxDecoration(
        color: c.paperSunk,
        borderRadius: BorderRadius.circular(Radii.xs),
        border: Border.all(color: c.lineSoft),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (loading)
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 1.4, color: c.ink3),
            )
          else
            Icon(icon, size: 15, color: c.ink3),
          const SizedBox(width: Space.x2),
          Flexible(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Type.tiny(c).copyWith(color: c.ink3),
            ),
          ),
        ],
      ),
    );
  }
}

/// 与服务端/Web 一致的附件引用写法：`attachment://<id>`。
String attachmentRef(String id) => 'attachment://$id';
