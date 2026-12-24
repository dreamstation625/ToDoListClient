import 'package:flutter/material.dart';

import '../design/app_theme.dart';
import '../design/tokens.dart';

/// 侧栏与登录页页脚上的版本号。
///
/// 只做展示，不处理点击——客户端目前没有检查更新能力，做成可点的按钮
/// 却点不开任何东西，比纯文字更令人困惑。等以后接入更新检查时再加交互。
///
/// 版本号为空时整块不渲染：留一行灰字写着「版本 --」比不显示更让人
/// 怀疑应用是不是坏了。
class ClientVersionLabel extends StatelessWidget {
  const ClientVersionLabel({super.key, required this.version});

  final String? version;

  @override
  Widget build(BuildContext context) {
    final v = version;
    if (v == null || v.isEmpty) return const SizedBox.shrink();
    final c = AppTheme.of(context).colors;
    return Semantics(
      label: '客户端版本 $v',
      child: Text(
        v,
        style: Type.tiny(c).copyWith(
          color: c.ink4,
          fontSize: 10.5,
          letterSpacing: 0.02,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}
