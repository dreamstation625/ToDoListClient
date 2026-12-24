import 'package:flutter/widgets.dart';

/// 应用内的品牌标识。
///
/// 图形取自 ToDoListCloud 的品牌资源 `assets/brand/todolistcloud.svg`，
/// 由它渲染成透明圆角图块存放在 `assets/brand/todolistcloud-mark.png`。
/// 之所以不直接引 SVG：Flutter 没有内置 SVG 渲染，为一个 24px 的图标
/// 引 `flutter_svg` 不划算；位图在 2x/3x 屏上也足够清晰。
///
/// 只做标识，不做文字标题——标题文案由调用方决定（侧栏是「待办」，
/// 登录页是「登录」），组件不替它们做产品命名。
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 24, this.semanticLabel = '待办'});

  final double size;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      'assets/brand/todolistcloud-mark.png',
      width: size,
      height: size,
      filterQuality: FilterQuality.medium,
      semanticLabel: semanticLabel,
    );
  }
}
