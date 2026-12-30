import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'tokens.dart';

/// 手动刷新按钮。
///
/// 列表页头部与筛选行的刷新入口。刷新中图标换成细圆环并禁用重复点击；
/// 结果反馈由调用方通过提示气泡给出（[showRefreshResult]）。
/// 窄屏只留方形图标，宽屏可带「刷新」文字。
class RefreshButton extends StatefulWidget {
  const RefreshButton({
    super.key,
    required this.onPressed,
    this.busy = false,
    this.showLabel = false,
    this.height = 36,
    this.borderless = false,
  });

  final VoidCallback onPressed;
  final bool busy;

  /// 是否在图标右边显示「刷新」文字。
  final bool showLabel;

  /// 按钮高度。与所在行的其他控件对齐（筛选行 30、页头 36 / 40）。
  final double height;

  /// 去掉边框，作为页头一排图标按钮之一（我的一天的窄屏日期行）。
  final bool borderless;

  @override
  State<RefreshButton> createState() => _RefreshButtonState();
}

class _RefreshButtonState extends State<RefreshButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context).colors;
    final enabled = !widget.busy;
    final fg = !enabled ? c.ink4 : (_hover ? c.ink : c.ink2);

    final content = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (widget.busy)
          SizedBox(
            width: 13,
            height: 13,
            child: CircularProgressIndicator(strokeWidth: 1.5, color: fg),
          )
        else
          Icon(Icons.refresh_rounded, size: 16, color: fg),
        if (widget.showLabel) ...[
          const SizedBox(width: Space.x2),
          Text('刷新', style: Type.small(c).copyWith(color: fg)),
        ],
      ],
    );

    return Tooltip(
      message: '刷新',
      waitDuration: const Duration(milliseconds: 600),
      child: Semantics(
        button: true,
        label: '刷新',
        enabled: enabled,
        child: MouseRegion(
          cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: enabled ? widget.onPressed : null,
            child: AnimatedContainer(
              duration: Motion.hover,
              curve: Motion.settle,
              height: widget.height,
              width: widget.showLabel ? null : widget.height,
              padding: widget.showLabel
                  ? const EdgeInsets.symmetric(horizontal: Space.x3)
                  : EdgeInsets.zero,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Radii.sm),
                border: widget.borderless
                    ? null
                    : Border.all(
                        color: _hover && enabled ? c.lineStrong : c.line,
                      ),
                color: _hover && enabled ? c.paperSunk : Colors.transparent,
              ),
              child: Center(widthFactor: 1, child: content),
            ),
          ),
        ),
      ),
    );
  }
}
