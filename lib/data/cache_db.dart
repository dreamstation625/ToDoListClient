import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

part 'cache_db.g.dart';

/// 离线缓存。
///
/// ## 为什么是「一张键值表 + JSON 快照」而不是给每个模型建表
///
/// 文档要求「列表、详情和视图通过 SQLite 获得本机可读状态」，但没规定
/// 必须把 `Task`、`Project`、`MyDay` 逐字段映射成列。这里刻意不这么做：
///
/// 1. **这是读缓存，不是本地数据库。** 服务端永远是权威，客户端从不
///    在本地做查询、聚合或关联——那些都已经有服务端接口。用不上列级
///    索引与 `WHERE`，建 20 张表只换来一堆样板代码。
/// 2. **模型字段会跟着契约漂移。** 每个模型手写 `toColumn/fromRow`
///    意味着契约加一个字段就要改两处（模型 + 表 + 映射），而漏改的表现
///    是「字段静默变成默认值」——最难查的一类 bug。存原始 JSON 则天然
///    跟随模型解析器，新字段自动进来。
/// 3. **快照与请求一一对应。** 每个缓存项就是「某个接口在某组参数下的
///    最后一次成功响应」，语义单一。要失效就整条删，不会留下半张表
///    的孤儿行。
///
/// 代价是放弃了「按字段查询缓存」。当前没有任何界面需要它，等真需要
/// 时再为那一处单独建表，而不是提前为 20 个模型都建。
///
/// ## 隔离
///
/// 文档第 4 节要求「按归一化地址与账号隔离缓存」。所以主键是
/// `scope`（实例地址 + 账号）加 `key`（接口标识），并且提供一个
/// `clearScope` 供退出登录时整段清掉。切换实例后旧 scope 的数据还在
/// 库里但读不到——这与「退出后立即隐藏原实例数据」的要求一致，
/// 同时保留「再次登录同一实例可继续用缓存」的能力。
@DriftDatabase(tables: [CacheEntries])
@DriftDatabase(tables: [CacheEntries])
class CacheDb extends _$CacheDb {
  CacheDb(super.e);

  /// 库结构版本。改表结构时必须同步 +1，否则老库不会触发迁移，
  /// 表现是「升级后读到旧表结构，字段全是默认值」。
  ///
  /// 当前是 1。缓存可以随时重建（丢了只是要联网重拉），所以将来加字段
  /// 优先考虑直接 `deleteTable` 重建，而不是写迁移。
  @override
  int get schemaVersion => 1;

  /// 打开默认位置的库。
  ///
  /// 位置交给 `path_provider`：Android 落在应用私有目录，Windows 落在
  /// `%APPDATA%`。不用 `getDatabasesPath()`，那是 sqflite 的 API。
  static Future<CacheDb> open() async {
    final dir = await getApplicationSupportDirectory();
    final file = File(p.join(dir.path, 'cache.sqlite'));
    return CacheDb(NativeDatabase.createInBackground(file));
  }

  /// 内存库。测试用，也给「拿不到可写目录」时兜底。
  static CacheDb memory() => CacheDb(NativeDatabase.memory());

  /* --- 读写 --------------------------------------------------------- */

  /// 写入一份快照。
  ///
  /// `syncedAt` 记的是「这次成功同步的时刻」，界面据此显示「数据截止
  /// 到几点」。离线时这个时间戳是用户判断内容新旧的唯一线索。
  Future<void> put(
    String scope,
    String key,
    Object json, {
    DateTime? syncedAt,
  }) async {
    await into(cacheEntries).insertOnConflictUpdate(
      CacheEntriesCompanion.insert(
        scope: scope,
        key: key,
        payload: jsonEncode(json),
        syncedAt: (syncedAt ?? DateTime.now()).toUtc(),
      ),
    );
  }

  /// 读一份快照。返回解码后的 JSON，未命中返回 null。
  ///
  /// 解码失败（比如上次写入被中断留下半截 JSON）当作未命中处理并顺手
  /// 删掉：留一条坏数据会让这个键永远读不出来，而用户看到的是
  /// 「离线时这一页永远是空的」。
  Future<Object?> get(String scope, String key) async {
    final row = await (select(cacheEntries)
          ..where((t) => t.scope.equals(scope) & t.key.equals(key))
          ..limit(1))
        .getSingleOrNull();
    if (row == null) return null;
    try {
      return jsonDecode(row.payload);
    } catch (_) {
      await deleteOne(scope, key);
      return null;
    }
  }

  /// 读一份快照连同同步时间。
  Future<({Object? data, DateTime? syncedAt})> getWithTime(
    String scope,
    String key,
  ) async {
    final row = await (select(cacheEntries)
          ..where((t) => t.scope.equals(scope) & t.key.equals(key))
          ..limit(1))
        .getSingleOrNull();
    if (row == null) return (data: null, syncedAt: null);
    try {
      return (data: jsonDecode(row.payload), syncedAt: row.syncedAt.toLocal());
    } catch (_) {
      await deleteOne(scope, key);
      return (data: null, syncedAt: null);
    }
  }

  Future<void> deleteOne(String scope, String key) async {
    await (delete(cacheEntries)
          ..where((t) => t.scope.equals(scope) & t.key.equals(key)))
        .go();
  }

  /// 清掉某个 scope 的全部缓存。
  ///
  /// 退出登录或切换实例时调用。**不删整个库**：同设备上别的实例的缓存
  /// 还有效，重新登录后可以立刻用。
  Future<void> clearScope(String scope) async {
    await (delete(cacheEntries)..where((t) => t.scope.equals(scope))).go();
  }

  /// 清掉所有过期条目。
  ///
  /// 只按时间清，不按 scope 清：一个用户可能连过很多实例，那些 scope
  /// 永远等不到 `clearScope`。留 30 天是为了「出差回来还能看到上次的
  /// 列表」，再久就没有意义了。
  Future<int> pruneOlderThan(Duration age) async {
    final cutoff = DateTime.now().toUtc().subtract(age);
    return (delete(cacheEntries)..where((t) => t.syncedAt.isSmallerThanValue(cutoff))).go();
  }

  /// 当前库占用的条目数与大致字节数。设置页显示用。
  Future<({int entries, int bytes})> stats(String scope) async {
    final rows = await (select(cacheEntries)..where((t) => t.scope.equals(scope))).get();
    var bytes = 0;
    for (final r in rows) {
      bytes += r.payload.length;
    }
    return (entries: rows.length, bytes: bytes);
  }
}

/// 缓存条目。
///
/// `payload` 是原始 JSON 文本而不是结构化的列，理由见 [CacheDb] 的类注释。
class CacheEntries extends Table {
  TextColumn get scope => text()();

  /// 接口标识，形如 `my-day:2026-12-03`、`tasks:project=X&status=open`。
  /// 参数变了就是另一个键，不需要手动失效。
  TextColumn get key => text()();

  TextColumn get payload => text()();

  /// 最后一次成功同步的时刻（UTC）。
  DateTimeColumn get syncedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {scope, key};
}
