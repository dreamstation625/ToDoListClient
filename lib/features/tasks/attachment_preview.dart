import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdfx/pdfx.dart';

import '../../design/app_theme.dart';
import '../../design/tokens.dart';

/// 附件预览弹窗。
///
/// 设计取舍：**不用外部程序打开**。早先的实现是把字节写到临时文件再交给
/// 系统关联程序（Windows 走默认阅读器、Android 走系统 PDF 组件），结果是
/// 用户点「预览」却跳出另一个应用、文件还留在磁盘上——观感像下载，也
/// 不符合「看一眼就关掉」的预期。这里改成应用内弹层，关掉即结束，
/// 没有临时文件残留。
///
/// 两类内容分开处理：
///   - 图片：`Image.memory` 直接渲染，Flutter 自带，支持缩放。
///   - PDF：服务端把 docx/xlsx/pptx 统一转成 PDF，用 pdfx 逐页渲染。
///     pdfx 在 Windows 上走 pdfium，Android/iOS 走系统原生实现，
///     不引入 WebView 那一层平台差异。
///
/// 只接收已取回的字节：下载与鉴权留在调用方，这个组件只管画，
/// 不持有 API 依赖，也就不会在这里重复处理 401/415 那些错误分支。
class AttachmentPreviewDialog extends StatefulWidget {
  const AttachmentPreviewDialog({
    super.key,
    required this.title,
    required this.bytes,
    required this.kind,
  });

  /// 弹窗标题，用附件原名。
  final String title;

  /// 预览内容。图片是原图字节，Office 是转换后的 PDF。
  final Uint8List bytes;

  /// 渲染方式。由调用方按扩展名判断，这里不再猜 MIME。
  final PreviewKind kind;

  @override
  State<AttachmentPreviewDialog> createState() => _AttachmentPreviewDialogState();
}

/// 预览内容的渲染方式。
enum PreviewKind { image, pdf, unsupported }

/// 按文件名推断渲染方式。
///
/// 为什么不用 mediaType：Office 文件预览返回的其实是 PDF，而它的
/// mediaType 仍是 docx 那一串；照 mediaType 判断会把 PDF 当图片渲染。
/// 这里的规则要和调用方的取件逻辑一致，放在一起以免两边漂移。
PreviewKind previewKindOf(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.pdf')) return PreviewKind.pdf;
  const imageExt = ['.png', '.jpg', '.jpeg', '.gif', '.webp', '.bmp'];
  for (final e in imageExt) {
    if (n.endsWith(e)) return PreviewKind.image;
  }
  const officeExt = ['.docx', '.xlsx', '.pptx'];
  for (final e in officeExt) {
    if (n.endsWith(e)) return PreviewKind.pdf;
  }
  return PreviewKind.unsupported;
}

class _AttachmentPreviewDialogState extends State<AttachmentPreviewDialog> {
  PdfController? _pdf;
  String? _pdfError;
  int _page = 1;
  int _pageCount = 1;

  @override
  void initState() {
    super.initState();
    // PdfController 在自己构造时就开始加载文档，不需要额外调 loadDocument；
    // 页数通过 PdfView 的 onDocumentLoaded 回调拿到。
    if (widget.kind == PreviewKind.pdf) {
      _pdf = PdfController(
        document: PdfDocument.openData(Future.value(widget.bytes)),
      );
    }
  }

  @override
  void dispose() {
    _pdf?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    return Dialog(
      // 预览要把内容尽量放大，留白只给外框。insetPadding 收窄到 32，
      // 小屏幕上仍然留出边距，别贴到屏幕边缘。
      insetPadding: const EdgeInsets.all(Space.x6),
      backgroundColor: c.paper,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.md),
      ),
      child: ConstrainedBox(
        // 上限而不是固定尺寸：小图片不必撑成一大块空白，
        // 大图又不会溢出屏幕。
        constraints: const BoxConstraints(maxWidth: 1000, maxHeight: 820),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _header(c),
            Flexible(child: _body(c)),
          ],
        ),
      ),
    );
  }

  Widget _header(AppColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(Space.x5, Space.x3, Space.x2, Space.x3),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.lineSoft)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Type.small(c).copyWith(
                color: c.ink,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (widget.kind == PreviewKind.pdf && _pdfError == null)
            Padding(
              padding: const EdgeInsets.only(right: Space.x3),
              child: Text(
                '$_page / $_pageCount',
                style: Type.tiny(c).copyWith(color: c.ink4),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.close_rounded, size: 19),
            color: c.ink3,
            tooltip: '关闭',
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _body(AppColors c) {
    switch (widget.kind) {
      case PreviewKind.image:
        return Padding(
          padding: const EdgeInsets.all(Space.x4),
          child: InteractiveViewer(
            // 长截图/大图要能放大看细节，不然缩在弹窗里没法用。
            maxScale: 5,
            child: Image.memory(
              widget.bytes,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => _hint(c, '图片解码失败，文件可能已损坏'),
            ),
          ),
        );

      case PreviewKind.pdf:
        if (_pdfError != null) return _hint(c, _pdfError!);
        final ctrl = _pdf;
        if (ctrl == null) return _hint(c, '正在加载…');
        return PdfView(
          controller: ctrl,
          scrollDirection: Axis.vertical,
          backgroundDecoration: BoxDecoration(color: c.paperSunk),
          builders: PdfViewBuilders<DefaultBuilderOptions>(
            options: const DefaultBuilderOptions(),
            // 加载态与错误态都别显示空白一片：转换/读取有延迟，
            // 空屏会让人以为点错了。
            documentLoaderBuilder: (_) => Center(
              child: Padding(
                padding: const EdgeInsets.all(Space.x8),
                child: Text('正在加载…', style: Type.small(c).copyWith(color: c.ink4)),
              ),
            ),
            pageBuilder: (context, pageImage, index, document) {
              return PhotoViewGalleryPageOptions(
                imageProvider: PdfPageImageProvider(
                  pageImage,
                  index,
                  document.id,
                ),
                // contained 起步：Word 转出来的页面通常比弹窗宽，
                // 先完整显示再让用户自己放大，比一上来就裁边好。
                minScale: PhotoViewComputedScale.contained,
                maxScale: PhotoViewComputedScale.contained * 4,
              );
            },
          ),
          onPageChanged: (p) {
            if (mounted) setState(() => _page = p);
          },
          onDocumentLoaded: (doc) {
            if (mounted) setState(() => _pageCount = doc.pagesCount);
          },
          onDocumentError: (e) {
            if (mounted) setState(() => _pdfError = 'PDF 渲染失败：$e');
          },
        );

      case PreviewKind.unsupported:
        return _hint(c, '这个格式暂不支持预览');
    }
  }

  Widget _hint(AppColors c, String text) {
    return Padding(
      padding: const EdgeInsets.all(Space.x8),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: Type.small(c).copyWith(color: c.ink3, height: 1.6),
      ),
    );
  }
}
