import 'package:flutter_test/flutter_test.dart';
import 'package:todolistclient/data/datetime.dart';
import 'package:todolistclient/data/local_store.dart';
import 'package:todolistclient/data/models.dart';

/// 这些是「错了也不会报错、只会在某天悄悄错一天」的逻辑，所以钉住它们。
/// 界面测试另见 widget 层，这里只测纯函数。
void main() {
  group('地址归一化', () {
    test('省略协议时补 http', () {
      final b = BaseUrl.tryParse('192.168.1.5:8081');
      expect(b?.value, 'http://192.168.1.5:8081');
    });

    test('去掉尾斜杠', () {
      final b = BaseUrl.tryParse('http://192.168.1.5:8081/');
      expect(b?.value, 'http://192.168.1.5:8081');
    });

    test('保留反向代理子路径', () {
      // 子路径是有意义的部署形态，不能在归一化时被抹掉。
      final b = BaseUrl.tryParse('https://example.com/todo/');
      expect(b?.value, 'https://example.com/todo');
      expect(b?.origin, 'https://example.com');
    });

    test('默认端口不写入', () {
      final b = BaseUrl.tryParse('https://example.com');
      expect(b?.value, 'https://example.com');
    });

    test('拒绝非法输入', () {
      expect(BaseUrl.tryParse(''), isNull);
      expect(BaseUrl.tryParse('   '), isNull);
      expect(BaseUrl.tryParse('ftp://example.com'), isNull);
    });

    test('识别 https', () {
      expect(BaseUrl.tryParse('https://a.com')?.isHttps, isTrue);
      expect(BaseUrl.tryParse('http://a.com')?.isHttps, isFalse);
    });
  });

  group('日期运算', () {
    test('加月不越界', () {
      // 1 月 31 日加一个月应落到 2 月最后一天，不是 3 月 3 日。
      expect(addMonthsIso('2026-01-31', 1), '2026-02-28');
      expect(addMonthsIso('2026-01-15', 1), '2026-02-15');
      expect(addMonthsIso('2026-12-15', 1), '2027-01-15');
    });

    test('周起点是周一', () {
      // 2026-12-02 是周三，所在周周一为 11-30。
      expect(startOfWeekIso('2026-12-02'), '2026-11-30');
      // 周日属于上一周的最后一天，不是下一周的开始。
      expect(startOfWeekIso('2026-12-06'), '2026-11-30');
      expect(startOfWeekIso('2026-11-30'), '2026-11-30');
    });

    test('月末', () {
      expect(endOfMonthIso('2026-02-10'), '2026-02-28');
      expect(endOfMonthIso('2028-02-10'), '2028-02-29');
      expect(endOfMonthIso('2026-12-05'), '2026-12-31');
    });

    test('跨年加天', () {
      expect(addDaysIso('2026-12-31', 1), '2027-01-01');
      expect(addDaysIso('2026-01-01', -1), '2025-12-31');
    });

    test('相对说法在合理区间就用人话', () {
      const today = '2026-12-02';
      expect(relativeDay('2026-12-02', today: today), '今天');
      expect(relativeDay('2026-12-03', today: today), '明天');
      expect(relativeDay('2026-12-01', today: today), '昨天');
      // 超过一周给日期，不再说「13 天后」——那种表达还要读者自己换算。
      expect(relativeDay('2026-12-20', today: today), contains('12 月 20 日'));
    });
  });

  group('计划时间点', () {
    test('日期精度只给日期', () {
      final p = PlanValue.date('2026-12-02', timeZone: 'Asia/Shanghai');
      expect(formatPlan(p, today: '2026-12-02'), '今天');
      expect(planInputTime(p), '');
    });

    test('有日期无时刻就是日期精度', () {
      final p = buildPlan('2026-12-05', '', 'Asia/Shanghai');
      expect(p?.kind, PlanKind.date);
      expect(p?.date, '2026-12-05');
    });

    test('有时刻就是绝对时刻', () {
      final p = buildPlan('2026-12-05', '14:30', 'Asia/Shanghai');
      expect(p?.kind, PlanKind.dateTime);
      expect(p?.at, isNotNull);
      // 往返：转成输入值应还原成同一个日期与时刻。
      expect(planInputDate(p), '2026-12-05');
      expect(planInputTime(p), '14:30');
    });

    test('空日期返回 null', () {
      expect(buildPlan('', '10:00', 'Asia/Shanghai'), isNull);
    });

    test('区间同一天只显示一次时刻', () {
      final s = buildPlan('2026-12-02', '10:00', 'Asia/Shanghai');
      final e = buildPlan('2026-12-02', '11:00', 'Asia/Shanghai');
      final text = formatPlanRange(s, e, today: '2026-12-02');
      // 同一天不该写成「今天 10:00 → 今天 11:00」。
      expect(text.contains('→'), isFalse);
    });
  });

  group('模型解析', () {
    test('缺字段时给安全默认值', () {
      // 后端加字段或某个字段为空时不能崩，界面要还能画出来。
      final t = Task.fromJson({'id': 'x', 'title': '只有标题'});
      expect(t.id, 'x');
      expect(t.title, '只有标题');
      expect(t.status, TaskStatus.notStarted);
      expect(t.priority, 0);
      expect(t.labels, isEmpty);
      expect(t.plannedStart, isNull);
    });

    test('状态解析未知值回落到待开始', () {
      expect(TaskStatus.parse('weird'), TaskStatus.notStarted);
      expect(TaskStatus.parse(null), TaskStatus.notStarted);
      expect(TaskStatus.parse('in_progress'), TaskStatus.inProgress);
    });

    test('未完成不含已取消', () {
      // 取消在统计里是独立一类，不能算作未完成。
      expect(TaskStatus.canceled.isOpen, isFalse);
      expect(TaskStatus.notStarted.isOpen, isTrue);
      expect(TaskStatus.inProgress.isOpen, isTrue);
      expect(TaskStatus.completed.isOpen, isFalse);
    });

    test('计划时间点两种形状都能读', () {
      final d = PlanValue.fromJson({'kind': 'date', 'date': '2026-12-02', 'timeZone': 'Asia/Shanghai'});
      expect(d?.date, '2026-12-02');
      expect(d?.at, isNull);

      final t = PlanValue.fromJson({
        'kind': 'date_time',
        'at': '2026-12-02T06:30:00Z',
        'timeZone': 'Asia/Shanghai',
      });
      expect(t?.at, '2026-12-02T06:30:00Z');
      expect(t?.date, isNull);
    });

    test('空计划时间点返回 null 而不是空对象', () {
      expect(PlanValue.fromJson(null), isNull);
      expect(PlanValue.fromJson({'kind': 'date', 'date': '', 'timeZone': 'UTC'}), isNull);
    });

    test('我的的一天按来源分组', () {
      final day = MyDay.fromJson({
        'date': '2026-12-02',
        'items': [
          {'id': 'a', 'title': '逾期的', 'sources': ['overdue']},
          {'id': 'b', 'title': '今天的', 'sources': ['scheduled']},
          {'id': 'c', 'title': '两条都中', 'sources': ['scheduled', 'overdue']},
        ],
        'scheduledCount': 2,
        'overdueCount': 2,
        'overdueTotal': 5,
        'hasMoreOverdue': true,
      });
      // 同时命中两条的归到逾期：它确实已经迟了，更需要被看见。
      expect(day.overdue.map((e) => e.task.id), ['a', 'c']);
      expect(day.scheduled.map((e) => e.task.id), ['b']);
      expect(day.hasMoreOverdue, isTrue);
      expect(day.overdueTotal, 5);
    });

    test('手动加入单独成组，不同时出现在今天计划里', () {
      final day = MyDay.fromJson({
        'date': '2026-12-02',
        'items': [
          {'id': 's', 'title': '今天的', 'sources': ['scheduled']},
          {'id': 'p', 'title': '我加的', 'sources': ['picked'], 'picked': true},
          {
            'id': 'sp',
            'title': '手动加入又撞上排期',
            'sources': ['scheduled', 'picked'],
            'picked': true,
          },
          {
            'id': 'op',
            'title': '手动加入又逾期',
            'sources': ['overdue', 'picked'],
            'picked': true,
          },
        ],
        'scheduledCount': 2,
        'overdueCount': 1,
        'overdueTotal': 1,
        'hasMoreOverdue': false,
      });
      // 手动加入组只放「不命中任何自动规则」的条目：否则同一条会在
      // 「今天」和「手动加入」里各出现一次。
      expect(day.picked.map((e) => e.task.id), ['p']);
      expect(day.scheduled.map((e) => e.task.id), ['s', 'sp']);
      expect(day.overdue.map((e) => e.task.id), ['op']);
    });

    test('日历按开始日期分桶，全天排在前', () {
      final w = CalendarWindow.fromJson({
        'from': '2026-12-01',
        'to': '2026-12-08',
        'today': '2026-12-02',
        'items': [
          {
            'type': 'task',
            'id': 't1',
            'title': '上午的会',
            'allDay': false,
            'startAt': '2026-12-02T02:00:00Z',
            'startDateLocal': '2026-12-02',
            'endDateLocal': '2026-12-02',
          },
          {
            'type': 'task',
            'id': 't2',
            'title': '全天的事',
            'allDay': true,
            'startDateLocal': '2026-12-02',
            'endDateLocal': '2026-12-02',
          },
        ],
      });
      final group = w.groupByDate()['2026-12-02']!;
      expect(group.length, 2);
      // 全天条目排在定时条目之前，与日历惯例一致。
      expect(group.first.title, '全天的事');
    });

    test('统计比率的分母口径', () {
      final s = StatsSummary.fromJson({
        'range': {'from': '2026-11-01', 'to': '2026-12-01'},
        'total': 10,
        'completed': 4,
        'canceled': 2,
        'onTime': 3,
        'late': 1,
      });
      // 完成率分母要减掉取消：8 而不是 10。
      expect(s.completionRate, closeTo(0.5, 1e-9));
      expect(s.onTimeRate, closeTo(0.75, 1e-9));
    });

    test('没有可算的按时率时返回 null 而不是 0', () {
      // 0% 会被读成「全都没按时」，而实际情况是「没有可比较的样本」。
      final s = StatsSummary.fromJson({
        'range': {'from': '2026-11-01', 'to': '2026-12-01'},
        'total': 0,
        'onTime': 0,
        'late': 0,
      });
      expect(s.onTimeRate, isNull);
      expect(s.completionRate, 0);
    });
  });

  group('工时展示', () {
    test('整天不折成天', () {
      // 工时里「1 天」读不出是多少小时，一律按小时写。
      expect(formatMinutes(1440), '24 小时');
      expect(formatMinutes(90), '1 小时 30 分');
      expect(formatMinutes(60), '1 小时');
      expect(formatMinutes(45), '45 分钟');
    });

    test('紧凑写法', () {
      expect(compactMinutes(90), '1.5h');
      expect(compactMinutes(120), '2h');
      expect(compactMinutes(45), '45m');
    });
  });
}
