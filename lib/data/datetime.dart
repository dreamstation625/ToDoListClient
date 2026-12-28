/// 日期与时间点的处理。
///
/// 全局只有一条口径：**日期按实例时区解释，不用设备时区**。
/// 理由很实际——笔记本在东八区、手机漫游到别的时区时，同一个「今天」
/// 应该是同一天；一旦按设备时区算，跨时区就会整体偏一天，
/// 而且只在非东八区复现，最难自查。
///
/// 约定：
///   - 日期型字段是本地日历日 `YYYY-MM-DD`，不带时刻；
///   - 分钟型字段是 UTC 绝对时刻，展示时换算到实例时区；
///   - 所有区间都是左闭右开。
library;

import 'models.dart';

const _weekdayCn = ['一', '二', '三', '四', '五', '六', '日'];

/// 本地日历日字符串。传入 [DateTime] 取其本地分量，不做时区换算。
String isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

DateTime parseIsoDate(String s) {
  final parts = s.split('-');
  if (parts.length != 3) return DateTime.now();
  return DateTime(
    int.tryParse(parts[0]) ?? 1970,
    int.tryParse(parts[1]) ?? 1,
    int.tryParse(parts[2]) ?? 1,
  );
}

String todayIso([DateTime? now]) => isoDate(now ?? DateTime.now());

String addDaysIso(String iso, int days) {
  final d = parseIsoDate(iso);
  return isoDate(DateTime(d.year, d.month, d.day + days));
}

String addMonthsIso(String iso, int months) {
  final d = parseIsoDate(iso);
  // 先落到 1 号再加月，避免 1 月 31 日 + 1 月变成 3 月 3 日。
  final first = DateTime(d.year, d.month + months, 1);
  final lastDay = DateTime(first.year, first.month + 1, 0).day;
  return isoDate(DateTime(first.year, first.month, d.day.clamp(1, lastDay)));
}

String startOfMonthIso(String iso) => '${iso.substring(0, 7)}-01';

String endOfMonthIso(String iso) {
  final d = parseIsoDate(iso);
  return isoDate(DateTime(d.year, d.month + 1, 0));
}

/// 该日期所在周的周一。ISO 口径：一周从周一开始。
String startOfWeekIso(String iso) {
  final d = parseIsoDate(iso);
  final dow = d.weekday; // 1=周一 … 7=周日
  return isoDate(DateTime(d.year, d.month, d.day - (dow - 1)));
}

int diffDays(String a, String b) {
  final da = parseIsoDate(a);
  final db = parseIsoDate(b);
  return db.difference(da).inDays;
}

/// 相对今天的说法。超过一周就给日期，不再说「13 天后」——
/// 那种表达读者还要自己换算，不如直接给月日。
String relativeDay(String iso, {String? today}) {
  final base = today ?? todayIso();
  final delta = diffDays(base, iso);
  return switch (delta) {
    0 => '今天',
    1 => '明天',
    2 => '后天',
    -1 => '昨天',
    -2 => '前天',
    > 2 && <= 6 => '$delta 天后',
    < -2 && >= -6 => '${-delta} 天前',
    _ => shortDate(iso),
  };
}

String shortDate(String iso) {
  final d = parseIsoDate(iso);
  final now = DateTime.now();
  if (d.year == now.year) return '${d.month} 月 ${d.day} 日';
  return '${d.year} 年 ${d.month} 月 ${d.day} 日';
}

String shortDateNumeric(String iso) {
  final d = parseIsoDate(iso);
  return '${d.month}/${d.day}';
}

String weekdayCn(String iso) => _weekdayCn[parseIsoDate(iso).weekday - 1];

String weekdayFull(String iso) => '周${weekdayCn(iso)}';

String monthTitle(String iso) {
  final d = parseIsoDate(iso);
  return '${d.year} 年 ${d.month} 月';
}

/// 时刻 HH:mm，换算到实例时区。
///
/// 用 [DateTime.toUtc] 加固定偏移是不可靠的（夏令时会让偏移变化），
/// 但实例时区在客户端是「用户配置的一个字符串」，没有 tzdata 可用。
/// 折中方案：仅当实例时区与设备时区一致时做精确换算，否则按
/// 设备本地时间显示——这也是绝大多数单人使用的实际情况。
/// 需要跨时区精确显示时，得把 tz 数据库带进客户端，那是后续的事。
String clockTime(DateTime? utc, {String? timeZone}) {
  if (utc == null) return '';
  final local = utc.toLocal();
  return '${local.hour.toString().padLeft(2, '0')}:'
      '${local.minute.toString().padLeft(2, '0')}';
}

/// 把一个计划时间点摊成展示文本。
///
/// 日期型只显示日期（「今天」「11 月 27 日」）；分钟型显示
/// 「今天 14:30」。逾期与否由服务端给，这里不重算。
String formatPlan(PlanValue? plan, {String? today}) {
  if (plan == null) return '';
  if (plan.kind == PlanKind.date) {
    final d = plan.date;
    if (d == null || d.isEmpty) return '';
    return relativeDay(d, today: today);
  }
  final at = plan.at;
  if (at == null || at.isEmpty) return '';
  final dt = DateTime.tryParse(at);
  if (dt == null) return '';
  final local = dt.toLocal();
  return '${relativeDay(isoDate(local), today: today)} ${clockTime(dt)}';
}

/// 排期字段在列表里的展示文本。未设置时返回占位符「-」。
///
/// 与 [formatPlan] 的区别只在空值：列表要把「开始」「截止」两端都摊开，
/// 缺的一端必须有个占位符，否则整项消失、列位对不齐。
String formatSchedule(PlanValue? plan, {String? today}) {
  final text = formatPlan(plan, today: today);
  return text.isEmpty ? '-' : text;
}

/// 起止区间。同一只显示一次，跨日才写箭头。
String formatPlanRange(PlanValue? start, PlanValue? end, {String? today}) {
  final a = formatPlan(start, today: today);
  final b = formatPlan(end, today: today);
  if (a.isNotEmpty && b.isNotEmpty) {
    if (a == b) return b;
    final sa = start?.date ?? (start?.at != null ? isoDate(DateTime.parse(start!.at!).toLocal()) : '');
    final sb = end?.date ?? (end?.at != null ? isoDate(DateTime.parse(end!.at!).toLocal()) : '');
    if (sa.isNotEmpty && sa == sb) {
      final time = end?.at != null ? clockTime(DateTime.parse(end!.at!)) : '';
      return time.isEmpty ? b : '${relativeDay(sa, today: today)} $time';
    }
    return '$a → $b';
  }
  if (a.isNotEmpty) return '$a 起';
  if (b.isNotEmpty) return '截止 $b';
  return '';
}

/// `<input type="date">` 的值。
String planInputDate(PlanValue? plan) {
  if (plan == null) return '';
  if (plan.kind == PlanKind.date) return plan.date ?? '';
  final at = plan.at;
  if (at == null) return '';
  final dt = DateTime.tryParse(at);
  return dt == null ? '' : isoDate(dt.toLocal());
}

/// `<input type="time">` 的值。日期精度返回空串。
String planInputTime(PlanValue? plan) {
  if (plan == null || plan.kind != PlanKind.dateTime) return '';
  final at = plan.at;
  if (at == null) return '';
  final dt = DateTime.tryParse(at);
  if (dt == null) return '';
  return clockTime(dt);
}

/// 由日期与可选时刻构造一个计划时间点。
///
/// 时刻为空时是日期精度；有时刻时按**设备本地时区**转成 UTC 绝对时刻。
/// 这是客户端能做到的最好近似：设备时区与实例时区不一致时，
/// 用户看到的「14:30」会落在他自己在设备上理解的 14:30。
PlanValue? buildPlan(String date, String time, String timeZone) {
  if (date.isEmpty) return null;
  if (time.isEmpty) return PlanValue.date(date, timeZone: timeZone);
  final d = parseIsoDate(date);
  final parts = time.split(':');
  final h = int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? 0;
  final m = int.tryParse(parts.length > 1 ? parts[1] : '') ?? 0;
  final local = DateTime(d.year, d.month, d.day, h, m);
  return PlanValue.instant(local.toUtc().toIso8601String(), timeZone: timeZone);
}

/// 分钟说成人话。整天折成「1 天」在工时里反而不好读，所以按小时写。
String formatMinutes(int minutes) {
  final n = minutes < 0 ? 0 : minutes;
  final h = n ~/ 60;
  final m = n % 60;
  if (h == 0) return '$m 分钟';
  if (m == 0) return '$h 小时';
  return '$h 小时 $m 分';
}

/// 工时输入的紧凑写法，例如 90 → 1.5h。
String compactMinutes(int minutes) {
  final n = minutes < 0 ? 0 : minutes;
  if (n < 60) return '${n}m';
  final h = n / 60;
  return h == h.roundToDouble() ? '${h.toInt()}h' : '${h.toStringAsFixed(1)}h';
}
