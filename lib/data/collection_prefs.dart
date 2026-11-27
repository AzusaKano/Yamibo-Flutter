import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'native_bridge.dart';

/// 合集实验开关（`ym_collection_prefs.json`）。
///
/// 关掉只**隐藏入口**，不删任何数据：书架第 4 枚胶囊与「加入合集」菜单项一起消失，
/// 重新打开就能看到原来的合集。与其他偏好同一套写法（单例 + 300ms 防抖落盘）。
class YmCollectionPrefs extends ChangeNotifier {
  YmCollectionPrefs._();

  static final YmCollectionPrefs instance = YmCollectionPrefs._();

  static const String _fileName = 'ym_collection_prefs.json';

  /// 默认关。
  bool enabled = false;

  static bool _loaded = false;
  static File? _file;
  static Timer? _saveTimer;

  static Future<File?> _prefsFile() async {
    final cached = _file;
    if (cached != null) return cached;
    final dir = await YmNative.filesDir();
    if (dir == null || dir.isEmpty) return null;
    return _file = File('$dir${Platform.pathSeparator}$_fileName');
  }

  /// 读档（首启调用一次；读不到就保持默认，不抛错）。
  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final file = await _prefsFile();
      if (file == null || !await file.exists()) return;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return;
      final json = jsonDecode(raw);
      if (json is! Map<String, Object?>) return;
      instance.enabled = (json['enabled'] as bool?) ?? false;
    } catch (_) {
      // 坏档当默认值
    }
  }

  void setEnabled(bool value) {
    if (enabled == value) return;
    enabled = value;
    notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 300), _save);
  }

  static Future<void> _save() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    try {
      final file = await _prefsFile();
      if (file == null) return;
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode(<String, Object?>{'enabled': instance.enabled}),
        flush: true,
      );
    } catch (_) {
      // 写失败只影响下次启动的默认值
    }
  }

  @visibleForTesting
  static void resetForTest({File? file, bool enabled = false}) {
    _saveTimer?.cancel();
    _saveTimer = null;
    _file = file;
    _loaded = false;
    instance.enabled = enabled;
  }

  @visibleForTesting
  static Future<void> saveNow() => _save();
}
