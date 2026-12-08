import 'dart:convert';

import '../design/app_version.dart';
import 'forum/forum_collection.dart';
import 'forum/forum_track.dart';
import 'library.dart';
import 'restore_counts.dart';

/// 整机备份的编解码与合并计划。
///
/// 纯数据层：不 import 任何页面；页面只调这里的四个入口
/// （[ymBuildBackup] / [ymParseBackup] / [ymPlanBackup] / [ymApplyBackup]）。
/// 文件格式的解析只在这里做，三个 store 只吃已经建好的模型。
///
/// 五类数据进同一个文件：本地书架、阅读历史、论坛记录（追帖 + 历史同表）、合集。
/// 离线内容、在线书签、登录态、阅读偏好、合集封面图都不进。

/// 备份文件的 schema 串。只认这一个：`yamibo.backup/N`（N>1）拒绝并提示升级，
/// 其余串判「不是备份文件」。
const String ymBackupSchema = 'yamibo.backup/1';

/// 解析备份时的三种失败。界面按 `code` 出文案，**不解析**异常文本。
abstract final class YmBackupError {
  /// 不是备份文件（认不出 schema / 不是 JSON / 不是对象）。
  static const String notBackup = 'notBackup';

  /// 备份来自更新版本的客户端。
  static const String tooNew = 'tooNew';

  /// 备份里没有可导入的内容。
  static const String empty = 'empty';
}

class YmBackupException implements Exception {
  const YmBackupException(this.code);

  /// 取 [YmBackupError] 里的三个值之一。
  final String code;

  @override
  String toString() => 'YmBackupException($code)';
}

/// 解析后的备份文件。各分区的元素已经是对应 store 的模型。
class YmBackupFile {
  const YmBackupFile({
    required this.appVersion,
    required this.appBuild,
    required this.exportedAt,
    required this.shelf,
    required this.history,
    required this.forumRecords,
    required this.collections,
  });

  final String appVersion;
  final int appBuild;
  final int exportedAt;

  final List<YmShelfEntry> shelf;
  final List<YmHistoryEntry> history;
  final List<ForumTrackRecord> forumRecords;
  final List<Collection> collections;

  int get shelfCount => shelf.length;

  int get historyCount => history.length;

  int get forumTrackCount =>
      forumRecords.where((e) => e.tracked).length;

  int get forumHistoryCount =>
      forumRecords.where((e) => !e.tracked).length;

  int get collectionCount => collections.length;

  /// 一律按数组实际长度重算，不信任文件里的 `counts`。
  Map<String, int> get counts => <String, int>{
    'shelf': shelfCount,
    'readingHistory': historyCount,
    'forumTracks': forumTrackCount,
    'forumHistory': forumHistoryCount,
    'collections': collectionCount,
  };

  bool get isEmpty =>
      shelf.isEmpty &&
      history.isEmpty &&
      forumRecords.isEmpty &&
      collections.isEmpty;
}

/// 导出：从三个 store 取快照，拼成文件体。
///
/// 先取一次安装包版本；读不到就留空，不写编造的版本号。
///
/// 编码顺序固定：`schema` → `appVersion` → `appBuild` → `exportedAt` → `counts`
/// → 四个数组。`readingHistory` 不写 `seq`，`collections` 用 `toLocalJson()`（带本地 id）。
Future<Map<String, Object?>> ymBuildBackup() async {
  await YmAppVersion.ensureLoaded();

  final library = YmLibrary.instance.backupSection();
  final shelf = (library['shelf'] as List<Object?>?) ?? const <Object?>[];
  final reading =
      (library['readingHistory'] as List<Object?>?) ?? const <Object?>[];
  final forum =
      (ForumTrackStore.instance.backupSection()['forumRecords']
              as List<Object?>?) ??
      const <Object?>[];
  final collections =
      (ForumCollectionStore.instance.backupSection()['collections']
              as List<Object?>?) ??
      const <Object?>[];

  var forumTracks = 0;
  for (final item in forum) {
    if (item is Map<String, Object?> && item['tracked'] == true) {
      forumTracks++;
    }
  }

  return <String, Object?>{
    'schema': ymBackupSchema,
    // 版本取自安装包（读到之前是空串 / 0），不写死。
    'appVersion': YmAppVersion.rawVersion,
    'appBuild': int.tryParse(YmAppVersion.rawBuild) ?? 0,
    'exportedAt': DateTime.now().millisecondsSinceEpoch,
    'counts': <String, Object?>{
      'shelf': shelf.length,
      'readingHistory': reading.length,
      'forumTracks': forumTracks,
      'forumHistory': forum.length - forumTracks,
      'collections': collections.length,
    },
    'shelf': shelf,
    'readingHistory': reading,
    'forumRecords': forum,
    'collections': collections,
  };
}

/// 解析：字符串 → 结构化备份。失败抛 [YmBackupException]。
///
/// 不信任 `counts`（一律按数组长度重算）；缺分区按空处理；id / tid 为空的条目丢弃。
YmBackupFile ymParseBackup(String raw) {
  if (raw.trim().isEmpty) {
    throw const YmBackupException(YmBackupError.notBackup);
  }

  Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    throw const YmBackupException(YmBackupError.notBackup);
  }
  if (decoded is! Map<String, Object?>) {
    // 能解成 JSON、但不是「一张带字段的表」（数组 / 字符串 / 数字）：同样不是备份。
    throw const YmBackupException(YmBackupError.notBackup);
  }

  final schema = decoded['schema'];
  final version = _schemaVersion(schema is String ? schema.trim() : '');
  if (version == null || version < 1) {
    throw const YmBackupException(YmBackupError.notBackup);
  }
  if (version > 1) {
    throw const YmBackupException(YmBackupError.tooNew);
  }

  final shelf = <YmShelfEntry>[];
  for (final item in _objectsOf(decoded['shelf'])) {
    final entry = YmShelfEntry.fromJson(item);
    if (entry.id.isEmpty) continue;
    shelf.add(entry);
  }

  final history = <YmHistoryEntry>[];
  for (final item in _objectsOf(decoded['readingHistory'])) {
    final entry = YmHistoryEntry.fromJson(item);
    if (entry.id.isEmpty) continue;
    history.add(entry);
  }

  final forum = <ForumTrackRecord>[];
  for (final item in _objectsOf(decoded['forumRecords'])) {
    final record = ForumTrackRecord.fromJson(item);
    if (record.tid.isEmpty) continue;
    forum.add(record);
  }

  final collections = <Collection>[];
  for (final item in _objectsOf(decoded['collections'])) {
    collections.add(Collection.fromLocalJson(item));
  }

  final file = YmBackupFile(
    appVersion: (decoded['appVersion'] as String?) ?? '',
    appBuild: (decoded['appBuild'] as num?)?.toInt() ?? 0,
    exportedAt: (decoded['exportedAt'] as num?)?.toInt() ?? 0,
    shelf: shelf,
    history: history,
    forumRecords: forum,
    collections: collections,
  );
  if (file.isEmpty) {
    throw const YmBackupException(YmBackupError.empty);
  }
  return file;
}

/// 计划：在内存里算出合并结果与计数，**不写任何 store**。
///
/// 预览与执行共用这一份计划：预览里的数字就是执行后发生的写入。
YmBackupPlan ymPlanBackup(YmBackupFile file) => YmBackupPlan(
  file: file,
  library: YmLibrary.instance.planRestoreFromBackup(
    shelf: file.shelf,
    history: file.history,
  ),
  tracks: ForumTrackStore.instance.planRestoreFromBackup(file.forumRecords),
  collections: ForumCollectionStore.instance.planRestoreFromBackup(
    file.collections,
  ),
);

/// 执行：把计划原样写进三个 store，返回各分区计数。
///
/// 不做跨 store 事务：三份文件本来就独立，解析与计划已经全部成功才会走到这里。
/// 单次写盘失败按既有静默降级处理，不中断其余 store。
Future<YmBackupResult> ymApplyBackup(YmBackupPlan plan) async {
  final library = await YmLibrary.instance.applyRestorePlan(plan.library);
  final tracks = await ForumTrackStore.instance.applyRestorePlan(plan.tracks);
  final collections = await ForumCollectionStore.instance.applyRestorePlan(
    plan.collections,
  );
  return YmBackupResult(
    library: library,
    tracks: tracks,
    collections: collections,
  );
}

/// 一份计划：文件、三个分区的预演结果。
class YmBackupPlan {
  const YmBackupPlan({
    required this.file,
    required this.library,
    required this.tracks,
    required this.collections,
  });

  final YmBackupFile file;
  final YmLibraryRestorePlan library;
  final YmTrackRestorePlan tracks;
  final YmCollectionRestorePlan collections;

  /// 真正会改到本机的条数（新增 + 更新）。为 0 时「导入」禁用。
  int get touched =>
      library.result.shelf.touched +
      library.result.history.touched +
      tracks.result.tracked.touched +
      tracks.result.history.touched +
      collections.counts.touched;

  bool get hasChanges => touched > 0;

  /// 论坛历史被截断的条数（0 = 不会截）。
  int get truncated => tracks.result.truncated;
}

/// 一次导入的结果计数（与计划同源，执行后原样返回）。
class YmBackupResult {
  const YmBackupResult({
    required this.library,
    required this.tracks,
    required this.collections,
  });

  final YmLibraryRestoreResult library;
  final YmTrackRestoreResult tracks;
  final YmCollectionRestoreCounts collections;
}

/* ------------------------------ 内部 ------------------------------ */

final RegExp _schemaPattern = RegExp(r'^yamibo\.backup/(\d+)$');

int? _schemaVersion(String schema) {
  final match = _schemaPattern.firstMatch(schema);
  if (match == null) return null;
  return int.tryParse(match.group(1)!);
}

/// 取一个分区里的对象数组：类型不对按空处理（沿用 store 的容错口径）。
Iterable<Map<String, Object?>> _objectsOf(Object? raw) {
  if (raw is! List<Object?>) return const <Map<String, Object?>>[];
  return <Map<String, Object?>>[
    for (final item in raw)
      if (item is Map<String, Object?>) item,
  ];
}
