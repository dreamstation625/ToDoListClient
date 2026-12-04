import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:todolistclient/data/local_store.dart';
import 'package:todolistclient/features/tasks/worklog_section.dart';

/// 工时计时起点的持久化。
///
/// 这一组测的是「存了什么、读回什么、隔离对不对」，都是纯存储逻辑。
/// 界面侧的恢复判断（超 24 小时丢弃）在 widget 测试里不易覆盖，
/// 但它的输入就是这里的读取结果，所以存储层必须可靠。
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const scope = 'http://127.0.0.1:8787|admin';
  const taskId = 'task-1';

  test('存进去的开始时刻能原样读回，精确到秒', () async {
    final store = LocalStore();
    final start = DateTime(2026, 12, 4, 9, 30, 15);
    await store.saveTimerStart(scope, taskId, start);

    final back = await store.readTimerStart(scope, taskId);
    expect(back, isNotNull);
    // 存的是 UTC ISO 串，读回来转本地；换时区不该改变这个「瞬时」。
    expect(back!.isAtSameMomentAs(start), isTrue);
  });

  test('没有计时时读回 null，不抛异常', () async {
    final store = LocalStore();
    expect(await store.readTimerStart(scope, taskId), isNull);
  });

  test('清除后读回 null', () async {
    final store = LocalStore();
    await store.saveTimerStart(scope, taskId, DateTime(2026, 12, 4, 9));
    await store.clearTimerStart(scope, taskId);
    expect(await store.readTimerStart(scope, taskId), isNull);
  });

  test('不同任务互不覆盖', () async {
    final store = LocalStore();
    await store.saveTimerStart(scope, 'a', DateTime(2026, 12, 4, 9));
    await store.saveTimerStart(scope, 'b', DateTime(2026, 12, 4, 10));

    expect((await store.readTimerStart(scope, 'a'))!.hour, 9);
    expect((await store.readTimerStart(scope, 'b'))!.hour, 10);
  });

  test('不同账号 / 实例互不串味', () async {
    final store = LocalStore();
    await store.saveTimerStart(scope, taskId, DateTime(2026, 12, 4, 9));
    // 同一个任务 id 在另一台实例上不该读到这台实例的计时。
    expect(
      await store.readTimerStart('http://other:9000|bob', taskId),
      isNull,
    );
  });

  test('存的值损坏时读回 null，而不是抛异常打断详情页', () async {
    SharedPreferences.setMockInitialValues({
      'timer:${Uri.encodeComponent(scope)}:${Uri.encodeComponent(taskId)}':
          'not-a-date',
    });
    final store = LocalStore();
    expect(await store.readTimerStart(scope, taskId), isNull);
  });

  test('新实例能读到旧实例写的值，证明真的落盘', () async {
    await LocalStore().saveTimerStart(scope, taskId, DateTime(2026, 12, 4, 8));
    final back = await LocalStore().readTimerStart(scope, taskId);
    expect(back, isNotNull);
    expect(back!.hour, 8);
  });

  group('恢复判定', () {
    final now = DateTime(2026, 12, 4, 15, 0, 0);

    test('刚开始的计时恢复出正确的已计时长度', () {
      final elapsed = restorableTimerElapsed(
        now.subtract(const Duration(minutes: 25)),
        now,
      );
      expect(elapsed, const Duration(minutes: 25));
    });

    test('跨过一夜但不到 24 小时仍然恢复', () {
      // 23 小时 59 分：还在容忍范围内，恢复出来其实是提醒用户「该停了」。
      final elapsed = restorableTimerElapsed(
        now.subtract(const Duration(hours: 23, minutes: 59)),
        now,
      );
      expect(elapsed, isNotNull);
    });

    test('超过 24 小时丢弃，避免提交荒唐工时', () {
      expect(
        restorableTimerElapsed(
          now.subtract(const Duration(hours: 24, minutes: 1)),
          now,
        ),
        isNull,
      );
      expect(
        restorableTimerElapsed(now.subtract(const Duration(days: 3)), now),
        isNull,
      );
    });

    test('起点在未来（系统时钟被改）丢弃，不显示负数', () {
      expect(
        restorableTimerElapsed(now.add(const Duration(minutes: 5)), now),
        isNull,
      );
    });

    test('刚好 24 小时整仍在容忍边界内', () {
      // 边界写死一次，避免以后有人把 `>` 改成 `>=` 时无人察觉。
      expect(
        restorableTimerElapsed(now.subtract(const Duration(hours: 24)), now),
        isNotNull,
      );
    });
  });
}
