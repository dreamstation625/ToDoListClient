import 'package:flutter/widgets.dart';

/// 设计令牌。
///
/// 刻意不用 Material 的 ThemeData 作为主要抽象：Material 的视觉意图
/// （涟漪、elevation、Roboto 度量）会把界面拉回通用安卓应用的样子，
/// 而这里要的是有排版主张的观感。所以颜色、字号、间距、时序全部
/// 自己定义，MaterialApp 只承担路由、本地化与手势基础设施。
///
/// 命名与 Web 版设计令牌一一对应，方便两套实现对照。

/// 色彩：暖白纸 + 墨 + 单一陶土红。
///
/// 只有一个强调色。待办工具的界面里，红色意味着「逾期」或「需要
/// 立刻注意」，多给一个强调色就会稀释这个信号。
@immutable
class AppColors {
  const AppColors({
    required this.paper,
    required this.paperSunk,
    required this.surface,
    required this.ink,
    required this.ink2,
    required this.ink3,
    required this.ink4,
    required this.line,
    required this.lineSoft,
    required this.lineStrong,
    required this.accent,
    required this.accentSoft,
    required this.accentInk,
    required this.ok,
    required this.okSoft,
    required this.warn,
    required this.warnSoft,
    required this.danger,
    required this.dangerSoft,
    required this.focus,
    required this.scrim,
    required this.isDark,
  });

  final Color paper;
  final Color paperSunk;
  final Color surface;

  final Color ink;
  final Color ink2;
  final Color ink3;
  final Color ink4;

  final Color line;
  final Color lineSoft;
  final Color lineStrong;

  final Color accent;
  final Color accentSoft;
  final Color accentInk;

  final Color ok;
  final Color okSoft;
  final Color warn;
  final Color warnSoft;
  final Color danger;
  final Color dangerSoft;

  final Color focus;
  final Color scrim;
  final bool isDark;

  static const light = AppColors(
    paper: Color(0xFFFBFAF7),
    paperSunk: Color(0xFFF4F2EC),
    surface: Color(0xFFFFFFFF),
    ink: Color(0xFF17160F),
    ink2: Color(0xFF56534A),
    ink3: Color(0xFF8C887B),
    ink4: Color(0xFFB5B1A3),
    line: Color(0xFFE4E0D4),
    lineSoft: Color(0xFFEEEBE2),
    lineStrong: Color(0xFFD3CEBE),
    accent: Color(0xFFB4432B),
    accentSoft: Color(0xFFF7ECE7),
    accentInk: Color(0xFF7D2D1A),
    ok: Color(0xFF446E4A),
    okSoft: Color(0xFFECF1E9),
    warn: Color(0xFF9A6B1F),
    warnSoft: Color(0xFFF8F1E0),
    danger: Color(0xFFA33A2B),
    dangerSoft: Color(0xFFF9ECE9),
    focus: Color(0xFF4A6B8A),
    scrim: Color(0x47171610),
    isDark: false,
  );

  /// 深色不是把浅色反相：底色压到接近黑但保留暖调，文字色降低饱和度
  /// 以免在暗背景上刺眼，强调色提亮一档保证对比度。
  static const dark = AppColors(
    paper: Color(0xFF131311),
    paperSunk: Color(0xFF0D0D0C),
    surface: Color(0xFF1A1A17),
    ink: Color(0xFFF0EDE4),
    ink2: Color(0xFFB3AE9F),
    ink3: Color(0xFF837F72),
    ink4: Color(0xFF5C594F),
    line: Color(0xFF2C2C27),
    lineSoft: Color(0xFF232320),
    lineStrong: Color(0xFF3D3D36),
    accent: Color(0xFFD96B4E),
    accentSoft: Color(0xFF2A1D18),
    accentInk: Color(0xFFF0B49F),
    ok: Color(0xFF7FA886),
    okSoft: Color(0xFF1B241C),
    warn: Color(0xFFCFA055),
    warnSoft: Color(0xFF27200F),
    danger: Color(0xFFD9786A),
    dangerSoft: Color(0xFF2A1917),
    focus: Color(0xFF7FA3C4),
    scrim: Color(0x94000000),
    isDark: true,
  );
}

/// 间距。4 的倍数，取常用档。
abstract final class Space {
  static const x1 = 4.0;
  static const x2 = 8.0;
  static const x3 = 12.0;
  static const x4 = 16.0;
  static const x5 = 24.0;
  static const x6 = 32.0;
  static const x7 = 40.0;
  static const x8 = 48.0;
  static const x9 = 64.0;
  static const x10 = 80.0;
}

/// 圆角。极克制：只有 2/4/6 与全圆，不出现 8 以上的柔和圆角。
abstract final class Radii {
  static const xs = 2.0;
  static const sm = 4.0;
  static const md = 6.0;
  static const full = 999.0;
}

/// 动效时序，按文档 6.7.5 的五层语义。
///
/// 曲线按时长与属性类型配对，不共用一条曲线：
///   - 颜色/阴影变化走 settle，慢一点才柔和；
///   - 进入的位移走 decelerate，落定自然减速；
///   - 离开走 accelerate，要走就干脆；
///   - 完成确认走轻过冲，只给值得愉悦的动作。
abstract final class Motion {
  static const tap = Duration(milliseconds: 90);
  static const press = Duration(milliseconds: 60);
  static const hover = Duration(milliseconds: 140);
  static const move = Duration(milliseconds: 200);
  static const expand = Duration(milliseconds: 300);
  static const page = Duration(milliseconds: 460);

  static const stagger = Duration(milliseconds: 55);
  static const staggerItem = Duration(milliseconds: 26);

  /// 缓入缓出，用于颜色、边框、透明度这类不涉及空间运动的属性。
  static const settle = Cubic(0.22, 0.61, 0.36, 1);

  /// 强减速，用于进入。
  static const out = Cubic(0.16, 1, 0.3, 1);

  /// 加速，用于离开。
  static const into = Cubic(0.4, 0, 1, 1);

  /// 轻过冲弹簧，用于完成、确认。
  static const spring = Cubic(0.34, 1.42, 0.64, 1);

  /// 列表项错峰进入的最大条数。超过这个数量再错峰，用户已经在等了。
  static const staggerCap = 6;

  /// 输入防抖。
  ///
  /// 250ms 是「打字停顿」与「等待感」之间的折中：低于 150ms 时，
  /// 中文输入法在拼音阶段的连续变更仍会打出多条请求；高于 400ms
  /// 会让停手后的结果出现明显延迟。
  static const debounce = Duration(milliseconds: 250);
}

/// 排版。
///
/// 显示字用衬线，界面字用无衬线。层级主要靠字号、字重和字距承担，
/// 而不是靠色块和边框——这是编辑式排版与仪表盘式排版的根本区别。
abstract final class Type {
  /// 显示字族。
  ///
  /// Source Serif 4 只含拉丁字形，中文会走 fallback 链。中文衬线必须
  /// 显式列出来：Flutter 的字体回退是按「同一个 style 里列出的族」
  /// 依次查找，不会因为主族是衬线就自动挑系统的衬线中文字体。
  /// 不写 fallback 的后果是标题的中文回落到无衬线默认族，
  /// 于是「中文黑体 + 英文衬线」混在一行里，看起来像字体没生效。
  static const display = 'SourceSerif';

  /// 随应用打包的衬线族 + 各平台系统中文衬线，按优先级排列。
  /// 安卓的 NotoSerifCJK、Windows 的宋体、macOS/iOS 的 Songti 都在列。
  static const displayFallback = <String>[
    'NotoSerifCJK', 'Noto Serif CJK SC', 'Source Han Serif SC',
    'Songti SC', 'STSong', 'SimSun', 'serif',
  ];

  static TextStyle displayLarge(AppColors c) => TextStyle(
        fontFamily: display,
        fontFamilyFallback: displayFallback,
        fontSize: 56,
        height: 1.08,
        letterSpacing: -1.4,
        fontWeight: FontWeight.w400,
        color: c.ink,
      );

  static TextStyle displayMedium(AppColors c) => TextStyle(
        fontFamily: display,
        fontFamilyFallback: displayFallback,
        fontSize: 40,
        height: 1.08,
        letterSpacing: -1.0,
        fontWeight: FontWeight.w400,
        color: c.ink,
      );

  static TextStyle displaySmall(AppColors c) => TextStyle(
        fontFamily: display,
        fontFamilyFallback: displayFallback,
        fontSize: 28,
        height: 1.14,
        letterSpacing: -0.6,
        fontWeight: FontWeight.w400,
        color: c.ink,
      );

  static TextStyle title(AppColors c) => TextStyle(
        fontSize: 17,
        height: 1.35,
        letterSpacing: -0.1,
        fontWeight: FontWeight.w500,
        color: c.ink,
      );

  static TextStyle body(AppColors c) => TextStyle(
        fontSize: 15,
        height: 1.6,
        color: c.ink,
      );

  static TextStyle bodyDim(AppColors c) => TextStyle(
        fontSize: 15,
        height: 1.6,
        color: c.ink2,
      );

  static TextStyle small(AppColors c) => TextStyle(
        fontSize: 13,
        height: 1.45,
        color: c.ink3,
      );

  static TextStyle tiny(AppColors c) => TextStyle(
        fontSize: 11.5,
        height: 1.4,
        color: c.ink3,
      );

  /// 小型大写标签。用于「今天」「逾期」这类元信息，
  /// 不写说明性长句——那些放在正文里。
  static TextStyle label(AppColors c) => TextStyle(
        fontSize: 11,
        height: 1.3,
        letterSpacing: 1.1,
        fontWeight: FontWeight.w600,
        color: c.ink3,
      );

  static TextStyle numeral(AppColors c) => TextStyle(
        fontFamily: display,
        fontFamilyFallback: displayFallback,
        fontSize: 30,
        height: 1,
        letterSpacing: -0.8,
        fontFeatures: const [FontFeature.tabularFigures()],
        color: c.ink,
      );
}
