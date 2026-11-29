/// 搜索节流：冷却 10.5s + 串行队列，跨重启有效。
///
/// 为什么还要自己节流（站点侧没有硬频控，2026-11-14 探针连搜 3 次全放行）：
/// 冷却一是防误触连点、二是给自己留退路——站点对「结果页形状的请求」的判定
/// 会随 IP / 时段变化（2026-11-15 被硬拦、2026-11-28 完全放行），把请求密度压住
/// 是唯一可控的变量。10.5s 对齐 y300 的 `ForumSearchTimingPolicy.defaultCooldown`。
///
/// 落盘路数与 `forum_session.json` 一致（`YmNative.filesDir()` + JSON）：
/// 工程里没有 `shared_preferences`（它依赖 `jni`，本机 NDK 是元数据桩）。
///
/// 翻页**不走这里**（同一 `searchid`，代价低），只受 [ForumHttp] 的 400ms 车道约束。
library;

import 'dart:convert';
import 'dart:io';

import '../native_bridge.dart' show YmNative;

/// 冷却起点（上次成功发起搜索的毫秒时间戳）的存取。
///
/// 抽成接口只为测试能注入内存实现——真机走文件。
abstract class ForumSearchStateStore {
  Future<int?> readLastAt();
  Future<void> writeLastAt(int ms);
}

/// 真机实现：`<filesDir>/forum_search_state.json`，内容 `{"lastAt": 1700000000000}`。
class FileForumSearchStateStore implements ForumSearchStateStore {
  const FileForumSearchStateStore();

  static const String _fileName = 'forum_search_state.json';

  Future<File?> _file() async {
    final dir = await YmNative.filesDir();
    if (dir == null || dir.isEmpty) return null;
    return File('$dir${Platform.pathSeparator}$_fileName');
  }

  @override
  Future<int?> readLastAt() async {
    try {
      final file = await _file();
      if (file == null || !await file.exists()) return null;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return null;
      final json = jsonDecode(raw);
      if (json is! Map<String, Object?>) return null;
      final v = json['lastAt'];
      return v is int ? v : null;
    } catch (_) {
      // 坏档当作「没有记录」：最多多放一次搜索，不阻塞
      return null;
    }
  }

  @override
  Future<void> writeLastAt(int ms) async {
    try {
      final file = await _file();
      if (file == null) return;
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(<String, Object?>{'lastAt': ms}), flush: true);
    } catch (_) {
      // 写失败只影响「重启后冷却是否还记得」，不阻塞搜索
    }
  }
}

/// 搜索节流器。
class ForumSearchRate {
  ForumSearchRate({
    this.cooldown = defaultCooldown,
    ForumSearchStateStore? store,
    DateTime Function()? clock,
  })  : _store = store ?? const FileForumSearchStateStore(),
        _clock = clock ?? DateTime.now;

  static const Duration defaultCooldown = Duration(milliseconds: 10500);

  /// 界面与客户端共用一个实例（冷却跨页面有效）。
  static final ForumSearchRate instance = ForumSearchRate();

  final Duration cooldown;
  final ForumSearchStateStore _store;
  final DateTime Function() _clock;

  int? _lastAtMs;
  bool _loaded = false;
  bool _active = false;

  /// 还剩多少秒可以搜（向上取整）。0 = 现在就能搜。
  ///
  /// 有搜索在跑时也返回非 0：界面显示「还要等 N 秒」比转圈更有信息量。
  Future<int> retryAfterSeconds() async {
    await _ensureLoaded();
    if (_active) return _activeRemain;
    final last = _lastAtMs;
    if (last == null) return 0;
    final remain = last + cooldown.inMilliseconds - _clock().millisecondsSinceEpoch;
    if (remain <= 0) return 0;
    return (remain / 1000).ceil();
  }

  /// 有搜索在跑时的剩余秒数：按冷却算，至少 1 秒（别显示「等 0 秒」）。
  int get _activeRemain {
    final last = _lastAtMs;
    if (last == null) return 1;
    final remain = last + cooldown.inMilliseconds - _clock().millisecondsSinceEpoch;
    if (remain <= 0) return 1;
    return (remain / 1000).ceil();
  }

  /// 占位并记时间戳（冷却从现在开始算）。
  ///
  /// 返回 false = 已有搜索在跑，调用方按「还要等 N 秒」处理，不排队等——
  /// 排队会让用户以为卡住了。
  Future<bool> begin() async {
    await _ensureLoaded();
    if (_active) return false;
    _active = true;
    final now = _clock().millisecondsSinceEpoch;
    _lastAtMs = now;
    await _store.writeLastAt(now);
    return true;
  }

  /// 释放占位。冷却不受影响（冷却从 [begin] 起算）。
  void end() => _active = false;

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    _lastAtMs = await _store.readLastAt();
  }
}
