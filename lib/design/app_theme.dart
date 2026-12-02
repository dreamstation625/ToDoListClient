import 'package:flutter/material.dart';

import 'tokens.dart';

/// 把设计令牌接进 Flutter 的主题系统。
///
/// 这里只做两件事：一是让 Material 的基础色与我们的令牌一致（否则
/// 系统控件、滚动条、输入光标会冒出默认蓝），二是把 [AppColors] 挂到
/// [ThemeExtension] 上，让任意深度的组件都能取到当前配色。
///
/// 刻意不配置 CardTheme、ChipTheme 之类的成组件默认值：本项目的
/// 组件全部自绘，配了也用不上，还会让人误以为改这里能改外观。
class AppTheme extends ThemeExtension<AppTheme> {
  const AppTheme({required this.colors});

  final AppColors colors;

  static AppTheme of(BuildContext context) {
    // 取不到扩展时回落到浅色，而不是抛异常——深色切换的那一帧
    // 可能刚好在旧主题下重建，抛异常会把整个界面打成红屏。
    return Theme.of(context).extension<AppTheme>() ??
        const AppTheme(colors: AppColors.light);
  }

  static ThemeData build(Brightness brightness) {
    final c = brightness == Brightness.dark ? AppColors.dark : AppColors.light;

    final base = ThemeData(
      brightness: brightness,
      useMaterial3: true,
      // 关掉 Material 的涟漪：它会盖住自己画的按压反馈，
      // 而且水波纹在长列表里会拖慢感知到的响应速度。
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      hoverColor: Colors.transparent,
      fontFamily: null,
      colorScheme: ColorScheme(
        brightness: brightness,
        primary: c.ink,
        onPrimary: c.paper,
        secondary: c.accent,
        onSecondary: c.paper,
        error: c.danger,
        onError: c.paper,
        surface: c.surface,
        onSurface: c.ink,
      ),
      scaffoldBackgroundColor: c.paper,
      canvasColor: c.paper,
      dividerColor: c.line,
      // 输入光标与选区跟随强调色，避免出现默认蓝。
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: c.ink,
        selectionColor: c.accent.withValues(alpha: 0.22),
        selectionHandleColor: c.accent,
      ),
      // 系统控件（日期选择器、下拉）跟随配色，不出现 Material 紫。
      datePickerTheme: DatePickerThemeData(
        backgroundColor: c.surface,
        headerBackgroundColor: c.paperSunk,
        headerForegroundColor: c.ink,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.md)),
        ),
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          // 默认的 Cupertino 滑入在桌面端很违和；用淡入 + 轻微上移。
          TargetPlatform.android: _FadeUpTransitionBuilder(),
          TargetPlatform.windows: _FadeUpTransitionBuilder(),
          TargetPlatform.iOS: _FadeUpTransitionBuilder(),
        },
      ),
      extensions: [AppTheme(colors: c)],
    );

    return base;
  }

  @override
  AppTheme copyWith({AppColors? colors}) => AppTheme(colors: colors ?? this.colors);

  /// 主题切换时的插值。只插值颜色，不插值尺寸——尺寸插值会让
  /// 切换瞬间的布局轻微跳动。时长取 hover 一档，颜色变化不需要
  /// 用页面级的时长。
  @override
  AppTheme lerp(covariant AppTheme? other, double t) {
    if (other == null) return this;
    return AppTheme(colors: _lerpColors(colors, other.colors, t));
  }

  static AppColors _lerpColors(AppColors a, AppColors b, double t) {
    Color m(Color x, Color y) => Color.lerp(x, y, t) ?? y;
    return AppColors(
      paper: m(a.paper, b.paper),
      paperSunk: m(a.paperSunk, b.paperSunk),
      surface: m(a.surface, b.surface),
      ink: m(a.ink, b.ink),
      ink2: m(a.ink2, b.ink2),
      ink3: m(a.ink3, b.ink3),
      ink4: m(a.ink4, b.ink4),
      line: m(a.line, b.line),
      lineSoft: m(a.lineSoft, b.lineSoft),
      lineStrong: m(a.lineStrong, b.lineStrong),
      accent: m(a.accent, b.accent),
      accentSoft: m(a.accentSoft, b.accentSoft),
      accentInk: m(a.accentInk, b.accentInk),
      ok: m(a.ok, b.ok),
      okSoft: m(a.okSoft, b.okSoft),
      warn: m(a.warn, b.warn),
      warnSoft: m(a.warnSoft, b.warnSoft),
      danger: m(a.danger, b.danger),
      dangerSoft: m(a.dangerSoft, b.dangerSoft),
      focus: m(a.focus, b.focus),
      scrim: m(a.scrim, b.scrim),
      isDark: t < 0.5 ? a.isDark : b.isDark,
    );
  }
}

/// 页面转场：淡入 + 6px 上移。
///
/// 进入用减速曲线、离开用加速曲线且更短——等长会让人感觉「先出后进」
/// 卡了一下。曲线与时长取自 [Motion]。
class _FadeUpTransitionBuilder extends PageTransitionsBuilder {
  const _FadeUpTransitionBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: Motion.out,
      reverseCurve: Motion.into,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.012),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }
}
