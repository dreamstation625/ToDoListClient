import 'package:flutter/widgets.dart';

import 'app_state.dart';

/// 数据版本变化时静默重载的 mixin。
///
/// [AppState.bumpRevision] 是所有写操作共用的信号：新建、保存、完成、
/// 删除都会使它自增。页面混入它之后不必关心「从哪个入口写入」——
/// 主框架的全局新建、另一个标签页或详情页里的修改，都能让当前页跟着更新。
///
/// 页面在 [onRevisionChanged] 里做**静默**重取：保留已有内容，不把列表
/// 闪成「载入中」。页面自己的写操作若已就地更新本地状态，必须走
/// [bumpOwn] 而不是直接调 `bumpRevision`——否则自己的写入也会绕回来
/// 重取一遍，既多打一次接口，也会把刚完成的任务从列表里抽走。
mixin RevisionRefresh<T extends StatefulWidget> on State<T> {
  AppState get appState;

  int? _seenRevision;
  bool _ownWrite = false;

  @override
  void initState() {
    super.initState();
    _seenRevision = appState.revision;
    appState.addListener(_onAppStateChanged);
  }

  @override
  void dispose() {
    appState.removeListener(_onAppStateChanged);
    super.dispose();
  }

  void _onAppStateChanged() {
    if (!mounted) return;
    final rev = appState.revision;
    if (rev == _seenRevision) return;
    _seenRevision = rev;
    if (_ownWrite) return;
    onRevisionChanged();
  }

  /// 本页写入成功后通知其他页面，同时标记自己不需要重取。
  void bumpOwn({bool remindersChanged = false}) {
    _ownWrite = true;
    try {
      appState.bumpRevision(remindersChanged: remindersChanged);
    } finally {
      _ownWrite = false;
      _seenRevision = appState.revision;
    }
  }

  /// 其他入口写入导致 [AppState.revision] 变化后的回调。实现方负责静默重取。
  void onRevisionChanged();
}
