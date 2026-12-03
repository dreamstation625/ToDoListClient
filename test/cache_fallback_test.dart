import 'package:flutter_test/flutter_test.dart';
import 'package:todolistclient/app/app_state.dart';
import 'package:todolistclient/data/api_client.dart';
import 'package:todolistclient/data/cache_db.dart';

/// `AppState.cached` 的回退语义单测。
///
/// 这层逻辑决定「断网时用户看到什么」，四条分支都必须锁住：
///   1. 联网成功 → 返回新数据 + 写缓存
///   2. 联网失败 + 有缓存 → 返回缓存 + 标记离线，**不抛异常**
///   3. 联网失败 + 无缓存 → 抛出原始错误（不能伪装成空数据）
///   4. 401 → 直接抛，不读缓存（必须走重新登录）
void main() {
  late CacheDb db;
  late AppState state;

  setUp(() {
    db = CacheDb.memory();
    state = AppState(cache: db);
    // 模拟已登录：设置缓存分区。真实流程里由 login/_attach 调
    // _setCacheScope，这里直接走同一个入口。
    state.debugSetCacheScope('http://h:1|admin');
  });

  tearDown(() async {
    await db.close();
    state.dispose();
  });

  test('联网成功时返回新数据并写缓存', () async {
    final v = await state.cached<Map<String, dynamic>>(
      key: 'k',
      fetch: () async => (value: {'v': 1}, snapshot: {'v': 1}),
      decode: (j) => (j! as Map).cast<String, dynamic>(),
    );
    expect(v['v'], 1);
    expect(state.showingCache, isFalse);
    expect(await db.get('http://h:1|admin', 'k'), isNotNull,
        reason: '成功读取后应已落缓存');
  });

  test('断网且有缓存时返回缓存，并标记离线', () async {
    await db.put('http://h:1|admin', 'k', {'v': 'cached'});

    final v = await state.cached<Map<String, dynamic>>(
      key: 'k',
      fetch: () async => throw const ApiException(
        status: 0,
        code: 'client.network',
        message: '无法连接服务',
      ),
      decode: (j) => (j! as Map).cast<String, dynamic>(),
    );

    expect(v['v'], 'cached');
    expect(state.showingCache, isTrue, reason: '必须标记离线，界面要提示');
    expect(state.lastSyncedAt, isNotNull, reason: '界面要显示「数据截止到几点」');
  });

  test('断网且无缓存时抛出原始错误，不伪装成空数据', () async {
    await expectLater(
      state.cached<Map<String, dynamic>>(
        key: 'missing',
        fetch: () async => throw const ApiException(
          status: 0,
          code: 'client.network',
          message: '无法连接服务',
        ),
        decode: (j) => (j! as Map).cast<String, dynamic>(),
      ),
      throwsA(isA<ApiException>()),
    );
  });

  test('401 不读缓存，直接抛出让界面走重新登录', () async {
    // 先塞一份「看起来还活着」的缓存。
    await db.put('http://h:1|admin', 'k', {'v': 'stale'});

    await expectLater(
      state.cached<Map<String, dynamic>>(
        key: 'k',
        fetch: () async => throw const ApiException(
          status: 401,
          code: 'auth.unauthorized',
          message: '会话已失效',
        ),
        decode: (j) => (j! as Map).cast<String, dynamic>(),
      ),
      throwsA(isA<ApiException>()),
    );
  });

  test('无 scope 时不读也不写缓存', () async {
    state.debugSetCacheScope(null);

    final v = await state.cached<Map<String, dynamic>>(
      key: 'k',
      fetch: () async => (value: {'v': 9}, snapshot: {'v': 9}),
      decode: (j) => (j! as Map).cast<String, dynamic>(),
    );
    expect(v['v'], 9);
    // 未登录时不该往库里写任何东西——否则会把上一个账号的数据
    // 串给下一个。
    expect(await db.stats('http://h:1|admin'), (entries: 0, bytes: 0));
  });

  test('缓存结构不兼容时当未命中，不崩', () async {
    // 塞一个与 decode 期望不符的形状（列表而非 map）。
    await db.put('http://h:1|admin', 'k', [1, 2, 3]);

    await expectLater(
      state.cached<Map<String, dynamic>>(
        key: 'k',
        fetch: () async => throw const ApiException(
          status: 0,
          code: 'client.network',
          message: '无法连接服务',
        ),
        decode: (j) => (j! as Map).cast<String, dynamic>(),
      ),
      throwsA(isA<ApiException>()),
      reason: '解码失败应当作未命中，最终抛原始错误而不是类型异常',
    );
  });
}
