import 'package:flutter_test/flutter_test.dart';
import 'package:todolistclient/data/cache_db.dart';

/// 缓存层单测。
///
/// 用内存库（`CacheDb.memory()`），不碰磁盘：这些用例要验证的是
/// 键值语义与自愈行为，与文件位置无关，而临时目录在 CI 上反而更容易
/// 出权限问题。
void main() {
  late CacheDb db;

  setUp(() => db = CacheDb.memory());
  tearDown(() => db.close());

  test('写入后能原样读回，含嵌套结构', () async {
    final payload = {
      'items': [
        {'id': 'a', 'title': '写发布说明', 'labels': ['紧急']},
        {'id': 'b', 'title': '对账', 'labels': <String>[]},
      ],
      'total': 2,
    };
    await db.put('http://h:1|admin', 'my-day:2026-12-03', payload);

    final got = await db.get('http://h:1|admin', 'my-day:2026-12-03');
    expect(got, isA<Map>());
    final map = got! as Map;
    expect(map['total'], 2);
    expect((map['items'] as List).length, 2);
    expect(((map['items'] as List).first as Map)['title'], '写发布说明');
  });

  test('未命中返回 null，不抛异常', () async {
    expect(await db.get('s', 'nope'), isNull);
  });

  test('scope 隔离：同一 key 在不同实例下互不可见', () async {
    // 文档第 4 节要求按「归一化地址 + 账号」隔离。这里用同 key 不同 scope
    // 验证：切换实例后旧数据读不到，重新切回仍能读到。
    await db.put('http://a|admin', 'tasks:open', {'v': 'A'});
    await db.put('http://b|admin', 'tasks:open', {'v': 'B'});

    expect(((await db.get('http://a|admin', 'tasks:open'))! as Map)['v'], 'A');
    expect(((await db.get('http://b|admin', 'tasks:open'))! as Map)['v'], 'B');
  });

  test('clearScope 只清自己那一段', () async {
    await db.put('http://a|admin', 'tasks:open', {'v': 'A'});
    await db.put('http://b|admin', 'tasks:open', {'v': 'B'});

    await db.clearScope('http://a|admin');

    expect(await db.get('http://a|admin', 'tasks:open'), isNull);
    expect(await db.get('http://b|admin', 'tasks:open'), isNotNull,
        reason: '清一个实例不该连带清掉另一个');
  });

  test('重复写同一个 key 是覆盖，不产生第二行', () async {
    const scope = 'http://a|admin';
    await db.put(scope, 'k', {'v': 1});
    await db.put(scope, 'k', {'v': 2});

    expect(((await db.get(scope, 'k'))! as Map)['v'], 2);
    expect((await db.stats(scope)).entries, 1);
  });

  test('坏数据自愈：读到半截 JSON 时当未命中并删掉', () async {
    const scope = 'http://a|admin';
    // 直接塞一条非法 JSON，模拟写入被中断。
    // 用 put 做不到（它会 encode），所以绕过接口写原始行。
    await db.into(db.cacheEntries).insert(
          CacheEntriesCompanion.insert(
            scope: scope,
            key: 'broken',
            payload: '{"items": [',
            syncedAt: DateTime.now().toUtc(),
          ),
        );

    expect(await db.get(scope, 'broken'), isNull);
    // 关键：不能留一条永远读不出来的坏行。
    expect((await db.stats(scope)).entries, 0,
        reason: '坏行应该被顺手删掉，否则这一页离线时永远空白');
  });

  test('syncedAt 能读回，用于显示「数据截止到几点」', () async {
    const scope = 'http://a|admin';
    final t = DateTime(2026, 12, 3, 9, 30);
    await db.put(scope, 'k', {'v': 1}, syncedAt: t);

    final got = await db.getWithTime(scope, 'k');
    expect(got.data, isNotNull);
    expect(got.syncedAt, isNotNull);
    // 存的是 UTC，读回转本地；比较到分钟即可，避免时区转换的毫秒误差。
    expect(got.syncedAt!.difference(t).inSeconds.abs(), lessThan(60));
  });

  test('pruneOlderThan 只清过期条目', () async {
    const scope = 'http://a|admin';
    await db.put(scope, 'old', {'v': 1}, syncedAt: DateTime.now().subtract(const Duration(days: 40)));
    await db.put(scope, 'fresh', {'v': 2}, syncedAt: DateTime.now());

    final removed = await db.pruneOlderThan(const Duration(days: 30));

    expect(removed, 1);
    expect(await db.get(scope, 'old'), isNull);
    expect(await db.get(scope, 'fresh'), isNotNull);
  });

  test('stats 统计条目数与字节量', () async {
    const scope = 'http://a|admin';
    await db.put(scope, 'k1', {'v': 'x'});
    await db.put(scope, 'k2', {'v': 'y'});

    final s = await db.stats(scope);
    expect(s.entries, 2);
    expect(s.bytes, greaterThan(0));
  });
}
