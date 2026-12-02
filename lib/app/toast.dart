import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// 轻量提示。
///
/// 同一时刻只保留最近一条：这个应用的操作几乎都是「立刻看到结果」的，
/// 堆三条提示会把视线从任务上拽走。错误停留更久，因为用户需要读完。
class ToastCenter extends ChangeNotifier {
  ToastCenter();

  ToastMessage? _current;
  ToastMessage? get current => _current;

  Timer? _timer;
  int _seq = 0;

  void show(String message) => _push(message, ToastTone.neutral, const Duration(milliseconds: 2200));

  void error(String message) =>
      _push(message, ToastTone.danger, const Duration(milliseconds: 5200));

  void dismiss() {
    _timer?.cancel();
    _current = null;
    notifyListeners();
  }

  void _push(String message, ToastTone tone, Duration stay) {
    _timer?.cancel();
    _seq++;
    _current = ToastMessage(id: _seq, text: message, tone: tone);
    notifyListeners();
    _timer = Timer(stay, () {
      if (_current?.id == _seq) {
        _current = null;
        notifyListeners();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

enum ToastTone { neutral, danger }

@immutable
class ToastMessage {
  const ToastMessage({required this.id, required this.text, required this.tone});

  final int id;
  final String text;
  final ToastTone tone;
}
