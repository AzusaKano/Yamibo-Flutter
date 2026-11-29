import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../cache/ym_cache_store.dart';
import '../native_bridge.dart';
import 'forum_track.dart';

/// 合集（Collection）：用户自己编的一串帖子。
///
/// 与 本地 / 在线 / 追帖 并列的第 4 个数据面，三者互不写入。
/// **合集只存结构**（谁在第几个组、第几条、叫什么），阅读进度一律读
/// [ForumTrackStore]，这里不存第二套进度。
///
/// 站点上的自动聚合不可靠（漫画版块游客不可见、标签页混排作品级与作者级、
/// 真实样本是「无标签无目录无前后话」的三无帖），所以合集是手动真相层。
/// 自动发现的接口留在 [CollectionCandidateFeed] / [CollectionDeltaChecker]，
/// 本期只有空实现。

/* ------------------------------ 模型 ------------------------------ */

/// 条目 / 合集的来源。本期只产生 [manual] 与 [imported]；
/// [discovered] 预留给自动候选，用途是将来在界面上区分「我编的 / 导进来的 /
/// 系统找的」，与统计无关。
enum CollectionOrigin { manual, imported, discovered }

/// 合集里的一条帖子。身份只有 [tid]。
@immutable
class CollectionEntry {
  const CollectionEntry({required this.tid, this.title = ''});

  final String tid;

  /// 显示名快照。加入合集时取帖子标题，用户改名就覆盖它。
  /// 空串时界面回退到追帖记录里的标题，再回退到「第 N 条」。
  final String title;

  CollectionEntry copyWith({String? title}) =>
      CollectionEntry(tid: tid, title: title ?? this.title);

  Map<String, Object?> toJson() =>
      <String, Object?>{'tid': tid, 'title': title};

  factory CollectionEntry.fromJson(Map<String, Object?> json) =>
      CollectionEntry(
        tid: (json['tid'] as String?) ?? '',
        title: (json['title'] as String?) ?? '',
      );
}

/// 一层分组。组名空串 = 无名组，渲染时不画组头。
@immutable
class CollectionGroup {
  const CollectionGroup({
    required this.id,
    this.name = '',
    this.entries = const <CollectionEntry>[],
  });

  final String id;
  final String name;
  final List<CollectionEntry> entries;

  bool get isUnnamed => name.trim().isEmpty;

  CollectionGroup copyWith({
    String? name,
    List<CollectionEntry>? entries,
  }) =>
      CollectionGroup(
        id: id,
        name: name ?? this.name,
        entries: entries ?? this.entries,
      );

  Map<String, Object?> toLocalJson() => <String, Object?>{
        'id': id,
        'name': name,
        'entries': entries.map((e) => e.toJson()).toList(),
      };

  factory CollectionGroup.fromLocalJson(Map<String, Object?> json) =>
      CollectionGroup(
        id: (json['id'] as String?) ?? '',
        name: (json['name'] as String?) ?? '',
        entries: _entriesOf(json['entries']),
      );
}

@immutable
class Collection {
  const Collection({
    required this.id,
    this.name = '',
    this.intro = '',
    this.coverTid = '',
    this.groups = const <CollectionGroup>[],
    this.origin = CollectionOrigin.manual,
    this.credit = '',
    this.createdAt = 0,
    this.updatedAt = 0,
    this.collapsedGroupIds = const <String>{},
  });

  /// 本地生成的身份，**不进导出文件**（导出物是内容不是身份）。
  final String id;
  final String name;
  final String intro;

  /// 封面取第一条的 tid；没有条目就是空串。
  final String coverTid;

  final List<CollectionGroup> groups;
  final CollectionOrigin origin;

  /// 导出时可选写入的「整理者」署名。
  final String credit;

  final int createdAt;
  final int updatedAt;

  /// 折叠的组（本地状态，不导出）。按合集持久化。
  final Set<String> collapsedGroupIds;

  /// 合集内全局顺序（跨组），序号即数组顺序。两位数字。
  List<CollectionEntry> get flatEntries =>
      <CollectionEntry>[for (final g in groups) ...g.entries];

  int get entryCount => groups.fold<int>(0, (n, g) => n + g.entries.length);

  bool get isEmpty => entryCount == 0;

  bool isCollapsed(String groupId) => collapsedGroupIds.contains(groupId);

  CollectionEntry? entryOf(String tid) {
    for (final g in groups) {
      for (final e in g.entries) {
        if (e.tid == tid) return e;
      }
    }
    return null;
  }

  CollectionGroup? groupOfEntry(String tid) {
    for (final g in groups) {
      for (final e in g.entries) {
        if (e.tid == tid) return g;
      }
    }
    return null;
  }

  Collection copyWith({
    String? name,
    String? intro,
    String? coverTid,
    List<CollectionGroup>? groups,
    CollectionOrigin? origin,
    String? credit,
    int? updatedAt,
    Set<String>? collapsedGroupIds,
  }) =>
      Collection(
        id: id,
        name: name ?? this.name,
        intro: intro ?? this.intro,
        coverTid: coverTid ?? this.coverTid,
        groups: groups ?? this.groups,
        origin: origin ?? this.origin,
        credit: credit ?? this.credit,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        collapsedGroupIds: collapsedGroupIds ?? this.collapsedGroupIds,
      );

  Map<String, Object?> toLocalJson() => <String, Object?>{
        'id': id,
        'name': name,
        'intro': intro,
        'coverTid': coverTid,
        'origin': origin.name,
        'credit': credit,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
        'collapsed': collapsedGroupIds.toList(),
        'groups': groups.map((g) => g.toLocalJson()).toList(),
      };

  factory Collection.fromLocalJson(Map<String, Object?> json) => Collection(
        id: (json['id'] as String?) ?? '',
        name: (json['name'] as String?) ?? '',
        intro: (json['intro'] as String?) ?? '',
        coverTid: (json['coverTid'] as String?) ?? '',
        origin: _originOf(json['origin']),
        credit: (json['credit'] as String?) ?? '',
        createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
        updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
        collapsedGroupIds: <String>{
          for (final id in (json['collapsed'] as List<Object?>?) ?? const [])
            if (id is String) id,
        },
        groups: <CollectionGroup>[
          for (final item in (json['groups'] as List<Object?>?) ?? const [])
            if (item is Map<String, Object?>)
              CollectionGroup.fromLocalJson(item),
        ],
      );
}

List<CollectionEntry> _entriesOf(Object? raw) => <CollectionEntry>[
      for (final item in (raw as List<Object?>?) ?? const [])
        if (item is Map<String, Object?>)
          if (((item['tid'] as String?) ?? '').isNotEmpty)
            CollectionEntry.fromJson(item),
    ];

CollectionOrigin _originOf(Object? raw) {
  if (raw is! String) return CollectionOrigin.manual;
  for (final v in CollectionOrigin.values) {
    if (v.name == raw) return v;
  }
  return CollectionOrigin.manual;
}

/* ------------------------------ 能力接口 ------------------------------ */

/// 候选章表来源：将来从标签页、搜索、同标题跨 tid 拿候选，填进合集。
/// 本期返回空列表，宿主不得因此禁用任何既有入口。
abstract class CollectionCandidateFeed {
  Future<List<CollectionCandidate>> candidates(String workKey);
}

class CollectionCandidate {
  const CollectionCandidate({required this.tid, this.title = ''});

  final String tid;
  final String title;
}

/// 更新检查：已知 tid 与新候选做差集 → 「有 N 条新的」。
/// 本期不接，宿主拿到空结果就当作「没有更新」。
abstract class CollectionDeltaChecker {
  Future<List<CollectionDelta>> check(Collection collection);
}

class CollectionDelta {
  const CollectionDelta({required this.tid, this.title = ''});

  final String tid;
  final String title;
}

/// URL / tid 收敛。本期唯一真做的能力：三种 URL 形态都收敛成纯 tid。
/// 接口化是为了将来支持 mod=tag 页、ptid=、带分页的链接，而不改调用方。
abstract class CollectionTidResolver {
  /// 认不出返回 null，由调用方提示。
  CollectionRef? resolve(String input);
}

class CollectionRef {
  const CollectionRef(this.tid);

  final String tid;
}

/// 排序策略。本期只实现 [ManualCollectionOrder]（序号即数组顺序）；
/// 预留按标题话序、先组后序，换策略不改数据。
///
/// 与方案文里的 `void apply(Collection)` 差在返回值：合集模型是不可变的，
/// 原地排序做不到，只能返回排好的新集合。渲染端调用点已经按这个签名接好。
abstract class CollectionOrderStrategy {
  Collection apply(Collection collection);
}

/// 序列化。v1 / v2 双读，只写 v2；[Collection] 的 `ext` 字段保留给 v3。
abstract class CollectionCodec {
  /// 编码成导出物。不含进度、不含 uid、不含缓存图、不含 `id`。
  Map<String, Object?> encode(Collection collection);

  /// 解码导入物。格式认不出时抛 [FormatException]。
  Collection decode(Map<String, Object?> json);
}

/* ------------------------------ 默认实现 ------------------------------ */

/// 手动排序：不动数组，原样返回。
class ManualCollectionOrder implements CollectionOrderStrategy {
  const ManualCollectionOrder();

  @override
  Collection apply(Collection collection) => collection;
}

/// 本期唯一的 codec 实现。
///
/// 写端只写 [kSchemaV2]；读端双读——v1 没有 `groups`，条目平铺在顶层
/// `entries`，合并成单个无名组。`schema` 缺失或未知按 v1 兜底。
class YamiboCollectionCodec implements CollectionCodec {
  const YamiboCollectionCodec();

  static const String kSchemaV2 = 'yamibo.collection/2';

  /// 一次性提示「按旧格式读了」。导入 sheet 读一次就消费掉。
  static bool legacyDecoded = false;

  @override
  Map<String, Object?> encode(Collection collection) {
    final flat = collection.flatEntries;
    return <String, Object?>{
      'schema': kSchemaV2,
      'name': collection.name,
      'intro': collection.intro,
      'coverTid': collection.coverTid.isNotEmpty
          ? collection.coverTid
          : (flat.isEmpty ? '' : flat.first.tid),
      'source': <String, Object?>{'credit': collection.credit},
      'groups': <Object?>[
        for (final g in collection.groups)
          <String, Object?>{
            'name': g.name,
            'entries': <Object?>[
              for (final e in g.entries)
                <String, Object?>{'tid': e.tid, 'title': e.title},
            ],
          },
      ],
      'ext': <String, Object?>{},
    };
  }

  @override
  Collection decode(Map<String, Object?> json) {
    final name = (json['name'] as String?)?.trim() ?? '';
    final groups = json['groups'];
    final now = DateTime.now().millisecondsSinceEpoch;
    final source = json['source'];
    final credit = source is Map<String, Object?>
        ? ((source['credit'] as String?) ?? '')
        : '';

    final parsed = <CollectionGroup>[];
    if (groups is List<Object?> && groups.isNotEmpty) {
      legacyDecoded = false;
      var i = 0;
      for (final item in groups) {
        if (item is! Map<String, Object?>) continue;
        final entries = _entriesOf(item['entries']);
        i++;
        parsed.add(CollectionGroup(id: 'g$i', name: (item['name'] as String?) ?? '', entries: entries));
      }
    } else {
      // v1：条目平铺在顶层。schema 缺失或未知也走这里。
      final entries = _entriesOf(json['entries']);
      if (entries.isEmpty) {
        throw const FormatException('没有可导入的条目');
      }
      legacyDecoded = (json['schema'] as String?) != kSchemaV2;
      parsed.add(CollectionGroup(id: 'g1', entries: entries));
    }

    if (parsed.every((g) => g.entries.isEmpty)) {
      throw const FormatException('没有可导入的条目');
    }

    final coverTid = (json['coverTid'] as String?) ?? '';
    return Collection(
      id: '',
      name: name,
      intro: (json['intro'] as String?) ?? '',
      coverTid: coverTid,
      groups: parsed,
      origin: CollectionOrigin.imported,
      credit: credit,
      createdAt: now,
      updatedAt: now,
    );
  }
}

/// 本期唯一真做的解析器：三种 URL / tid 形态收敛成纯 tid。
///
/// 认不出的输入返回 null（调用方提示），**不要猜**：粘贴 `misc.php?mod=tag`
/// 这类页面塞进来一堆 tid 比拒绝更糟。
class YamiboTidResolver implements CollectionTidResolver {
  const YamiboTidResolver();

  static final RegExp _threadHtml =
      RegExp(r'thread-(\d{1,9})-\d{1,4}-\d{1,4}\.html');
  static final RegExp _threadHtmlShort = RegExp(r'thread-(\d{1,9})\.html');
  static final RegExp _queryTid = RegExp(r'[?&](?:amp;)?tid=(\d{1,9})');
  static final RegExp _bareTid = RegExp(r'^\d{1,9}$');

  @override
  CollectionRef? resolve(String input) {
    final text = input.trim();
    if (text.isEmpty) return null;
    if (_bareTid.hasMatch(text)) return CollectionRef(text);
    final html = _threadHtml.firstMatch(text) ?? _threadHtmlShort.firstMatch(text);
    if (html != null) return CollectionRef(html.group(1)!);
    final query = _queryTid.firstMatch(text);
    if (query != null) return CollectionRef(query.group(1)!);
    return null;
  }

  /// 把整段粘贴（多行，每行一个链接 / tid）拆成 tid 列表，认不出的行丢掉。
  List<CollectionRef> resolveAll(String input) {
    final out = <CollectionRef>[];
    final seen = <String>{};
    for (final line in input.split(RegExp(r'[\r\n]+'))) {
      final ref = resolve(line);
      if (ref == null) continue;
      if (!seen.add(ref.tid)) continue;
      out.add(ref);
    }
    return out;
  }
}

/// 候选章表：本期空实现。
class EmptyCollectionCandidateFeed implements CollectionCandidateFeed {
  const EmptyCollectionCandidateFeed();

  @override
  Future<List<CollectionCandidate>> candidates(String workKey) async =>
      const <CollectionCandidate>[];
}

/// 更新检查：本期空实现（宿主拿到空结果就当作「没有更新」）。
class EmptyCollectionDeltaChecker implements CollectionDeltaChecker {
  const EmptyCollectionDeltaChecker();

  @override
  Future<List<CollectionDelta>> check(Collection collection) async =>
      const <CollectionDelta>[];
}

/* ------------------------------ 存储 ------------------------------ */

/// 合集 store（纯本地，不写站点、不需要登录）。
///
/// 与 [ForumTrackStore] 同构（单例 + 防抖落盘 + 坏档降级），但两套数据互不读写：
/// 合集只记结构，进度全读 [ForumTrackStore]。
class ForumCollectionStore extends ChangeNotifier {
  ForumCollectionStore._();

  static final ForumCollectionStore instance = ForumCollectionStore._();

  final List<Collection> _collections = <Collection>[];

  /// 运行期失效判定结果，按 `合集 id → tid 集合` 存，**不落盘、不导出**。
  final Map<String, Set<String>> _invalid = <String, Set<String>>{};

  static const String _fileName = 'ym_forum_collections.json';

  static bool _loaded = false;
  static File? _file;
  static Timer? _saveTimer;

  static Future<File?> _storeFile() async {
    final cached = _file;
    if (cached != null) return cached;
    final dir = await YmNative.filesDir();
    if (dir == null || dir.isEmpty) return null;
    return _file = File('$dir${Platform.pathSeparator}$_fileName');
  }

  /// 启动时调用：坏档按空列表，不抛错。
  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final file = await _storeFile();
      if (file == null || !await file.exists()) return;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return;
      final json = jsonDecode(raw);
      if (json is! Map<String, Object?>) return;
      final saved = json['collections'];
      if (saved is! List<Object?>) return;
      for (final item in saved) {
        if (item is! Map<String, Object?>) continue;
        final collection = Collection.fromLocalJson(item);
        if (collection.id.isEmpty) continue;
        instance._collections.add(collection);
      }
      instance._sort();
    } catch (_) {
      // 坏档不影响启动
    }
  }

  static Future<void> _save() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    try {
      final file = await _storeFile();
      if (file == null) return;
      final payload = <String, Object?>{
        'collections':
            instance._collections.map((e) => e.toLocalJson()).toList(),
      };
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(payload), flush: true);
    } catch (_) {
      // 写失败只影响「下次启动还记不记得」
    }
  }

  static void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), _save);
  }

  /// 仅供测试：指定存档文件并复位内存态（`file` 传 null 模拟通道缺失）。
  @visibleForTesting
  static void resetForTest({File? file}) {
    _saveTimer?.cancel();
    _saveTimer = null;
    _file = file;
    _loaded = false;
    instance._collections.clear();
    instance._invalid.clear();
  }

  /// 仅供测试：跳过防抖即时落盘。
  @visibleForTesting
  static Future<void> saveNow() => _save();

  /* ------------------------------- 读出口 ------------------------------- */

  /// 全部合集，按最近更新倒序。界面上的行顺序就是它。
  List<Collection> get collections => List<Collection>.unmodifiable(_collections);

  Collection? byId(String id) {
    for (final c in _collections) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// 判重：剥掉副本后缀后同名即算重复（与文件名一个口径）。
  bool hasName(String name) =>
      _collections.any((c) => stripCopySuffix(c.name) == stripCopySuffix(name));

  /// 名字本身是否被占用（不剥后缀）。副本命名要它，否则
  /// `甲（导入 2）` 会被判成与 `甲` 同名，编号永远顺延不下去。
  bool _hasExactName(String name) => _collections.any((c) => c.name == name);

  Set<String> invalidOf(String collectionId) =>
      _invalid[collectionId] ?? const <String>{};

  bool isInvalid(String collectionId, String tid) =>
      _invalid[collectionId]?.contains(tid) ?? false;

  /// 副本后缀：`（导入）` / `（导入 2）`。判重与命名都按剥掉后缀的名字比。
  static final RegExp _copySuffix = RegExp(r'（导入(?: \d+)?）$');

  static String stripCopySuffix(String name) =>
      name.replaceFirst(_copySuffix, '').trim();

  /// 原名 + `（导入）`，重名顺延 `（导入 2）`、`（导入 3）`。
  String copyNameFor(String name) {
    final base = stripCopySuffix(name);
    if (!_hasExactName('$base（导入）')) return '$base（导入）';
    for (var i = 2; i < 1000; i++) {
      final candidate = '$base（导入 $i）';
      if (!_hasExactName(candidate)) return candidate;
    }
    return '$base（导入 ${DateTime.now().millisecondsSinceEpoch}）';
  }

  /* ------------------------------- 写入口 ------------------------------- */

  void _replace(String id, Collection Function(Collection old) f) {
    final index = _collections.indexWhere((c) => c.id == id);
    if (index < 0) return;
    final next = f(_collections[index]);
    _collections[index] = next.copyWith(
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _sort();
    notifyListeners();
    _scheduleSave();
  }

  void _sort() {
    _collections.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  /// 本地 id 序号。时间戳在同一微秒内会撞（新建合集 + 建组 + 加条目连着调），
  /// 撞了会让「跨组移动」退化成同组移动，所以拼一个自增尾数。
  int _idSeq = 0;

  String _newId(String prefix) =>
      '$prefix${DateTime.now().microsecondsSinceEpoch}${(_idSeq++).toRadixString(16)}';

  /// 新建合集。默认带**一个无名组**，不强制先起组名。
  Collection createCollection({
    String name = '',
    String intro = '',
    CollectionOrigin origin = CollectionOrigin.manual,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final collection = Collection(
      id: _newId('c'),
      name: name.trim(),
      intro: intro.trim(),
      groups: <CollectionGroup>[
        CollectionGroup(id: _newId('g')),
      ],
      origin: origin,
      createdAt: now,
      updatedAt: now,
    );
    _collections.add(collection);
    _sort();
    notifyListeners();
    _scheduleSave();
    return collection;
  }

  /// 导入：永远新建副本，绝不覆盖。同名由调用方先判重并确认。
  Collection importCollection(Collection source, {bool asCopy = true}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final name = asCopy && hasName(source.name)
        ? copyNameFor(source.name)
        : source.name;
    final restored = Collection(
      id: _newId('c'),
      name: name,
      intro: source.intro,
      coverTid: source.coverTid,
      groups: <CollectionGroup>[
        for (final g in source.groups)
          CollectionGroup(
            id: _newId('g'),
            name: g.name,
            entries: List<CollectionEntry>.from(g.entries),
          ),
      ],
      origin: CollectionOrigin.imported,
      credit: source.credit,
      createdAt: now,
      updatedAt: now,
    );
    _collections.add(restored);
    _sort();
    notifyListeners();
    _scheduleSave();
    return restored;
  }

  void rename(String id, String name) =>
      _replace(id, (c) => c.copyWith(name: name.trim()));

  void setIntro(String id, String intro) =>
      _replace(id, (c) => c.copyWith(intro: intro.trim()));

  void setCredit(String id, String credit) =>
      _replace(id, (c) => c.copyWith(credit: credit.trim()));

  /// 删除合集。只删结构与本机封面，追帖 / 历史进度一律不动。
  bool deleteCollection(String id) {
    final before = _collections.length;
    _collections.removeWhere((c) => c.id == id);
    _invalid.remove(id);
    if (_collections.length == before) return false;
    unawaited(YmCache.instance.deleteCollectionCover(id));
    notifyListeners();
    _scheduleSave();
    return true;
  }

  /// 新建分组，返回组 id。只做一层。
  String? addGroup(String collectionId, String name) {
    final group = CollectionGroup(id: _newId('g'), name: name.trim());
    var ok = false;
    _replace(collectionId, (c) {
      ok = true;
      return c.copyWith(groups: <CollectionGroup>[...c.groups, group]);
    });
    return ok ? group.id : null;
  }

  void renameGroup(String collectionId, String groupId, String name) =>
      _replace(collectionId, (c) {
        return c.copyWith(groups: <CollectionGroup>[
          for (final g in c.groups)
            if (g.id == groupId) g.copyWith(name: name.trim()) else g,
        ]);
      });

  /// 删组：组内条目一并去掉。只在用户自己动手时调用，空组不自动删。
  void deleteGroup(String collectionId, String groupId) {
    _replace(collectionId, (c) {
      final groups = <CollectionGroup>[
        for (final g in c.groups)
          if (g.id != groupId) g,
      ];
      // 全删光时留一个无名组，避免内页没有任何落脚点。
      if (groups.isEmpty) {
        return c.copyWith(
          groups: <CollectionGroup>[CollectionGroup(id: _newId('g'))],
          collapsedGroupIds: <String>{},
        );
      }
      return c.copyWith(
        groups: groups,
        collapsedGroupIds: <String>{...c.collapsedGroupIds}..remove(groupId),
      );
    });
  }

  void toggleGroupCollapsed(String collectionId, String groupId) =>
      _replace(collectionId, (c) {
        final next = <String>{...c.collapsedGroupIds};
        if (!next.remove(groupId)) next.add(groupId);
        return c.copyWith(collapsedGroupIds: next);
      });

  /// 加入条目。返回 false 表示已经在这个合集里（调用方给 toast，不静默）。
  ///
  /// [groupId] 为空时进第一个组。
  bool addEntry({
    required String collectionId,
    required String tid,
    String title = '',
    String? groupId,
  }) {
    if (tid.isEmpty) return false;
    final collection = byId(collectionId);
    if (collection == null) return false;
    if (collection.entryOf(tid) != null) return false;

    var added = false;
    _replace(collectionId, (c) {
      final groups = <CollectionGroup>[...c.groups];
      var target = groups.indexWhere((g) => g.id == groupId);
      if (target < 0) {
        if (groups.isEmpty) {
          groups.add(CollectionGroup(id: _newId('g')));
        }
        target = 0;
      }
      final entry = CollectionEntry(tid: tid, title: title.trim());
      groups[target] = groups[target].copyWith(
        entries: <CollectionEntry>[...groups[target].entries, entry],
      );
      added = true;
      return c.copyWith(groups: groups);
    });
    if (added) {
      _invalid[collectionId]?.remove(tid); // 失效判定可能因此过期，界面会重判
    }
    return added;
  }

  /// 改条目显示名。传空串 = 回到「跟着帖子标题走」。
  void renameEntry(String collectionId, String tid, String title) {
    final clean = title.trim();
    _replace(collectionId, (c) => c.copyWith(
          groups: <CollectionGroup>[
            for (final g in c.groups)
              g.copyWith(
                entries: <CollectionEntry>[
                  for (final e in g.entries)
                    if (e.tid == tid) e.copyWith(title: clean) else e,
                ],
              ),
          ],
        ));
  }

  /// 从合集移除一条。只动结构。
  void removeEntry(String collectionId, String tid) {
    _replace(collectionId, (c) => c.copyWith(
          groups: <CollectionGroup>[
            for (final g in c.groups)
              g.copyWith(
                entries: <CollectionEntry>[
                  for (final e in g.entries)
                    if (e.tid != tid) e,
                ],
              ),
          ],
        ));
    _invalid.remove(collectionId);
  }

  /// 移动条目。序号按合集内全局顺序重排（数组顺序即序号）。
  ///
  /// [toGroupId] 为空时在同一组内移动；[toIndex] 为空时落到目标组末尾。
  bool moveEntry({
    required String collectionId,
    required String tid,
    String? toGroupId,
    int? toIndex,
  }) {
    final collection = byId(collectionId);
    if (collection == null) return false;
    final from = collection.groupOfEntry(tid);
    if (from == null) return false;
    final target = toGroupId ?? from.id;

    var moved = false;
    _replace(collectionId, (c) {
      final groups = <CollectionGroup>[...c.groups];
      final fromIndex = groups.indexWhere((g) => g.id == from.id);
      final toGroupIndex = groups.indexWhere((g) => g.id == target);
      if (fromIndex < 0 || toGroupIndex < 0) return c;

      final entry = groups[fromIndex].entries.firstWhere((e) => e.tid == tid);
      final fromEntries = <CollectionEntry>[
        for (final e in groups[fromIndex].entries)
          if (e.tid != tid) e,
      ];
      final toEntries = fromIndex == toGroupIndex
          ? fromEntries
          : <CollectionEntry>[...groups[toGroupIndex].entries];
      var index = toIndex ?? toEntries.length;
      if (index < 0) index = 0;
      if (index > toEntries.length) index = toEntries.length;
      toEntries.insert(index, entry);

      groups[fromIndex] = groups[fromIndex].copyWith(entries: fromEntries);
      groups[toGroupIndex] = groups[toGroupIndex].copyWith(entries: toEntries);
      moved = true;
      return c.copyWith(groups: groups);
    });
    return moved;
  }

  /// 同组内上移 / 下移一位（跨组边界不动）。
  bool nudgeEntry(String collectionId, String tid, int delta) {
    final collection = byId(collectionId);
    if (collection == null) return false;
    for (final g in collection.groups) {
      final index = g.entries.indexWhere((e) => e.tid == tid);
      if (index < 0) continue;
      final next = index + delta;
      if (next < 0 || next >= g.entries.length) return false;
      return moveEntry(
        collectionId: collectionId,
        tid: tid,
        toGroupId: g.id,
        toIndex: next,
      );
    }
    return false;
  }

  /// 批量编辑页的提交口：组顺序、组名、条目顺序与条目名一次写回。
  ///
  /// 编辑页在内存里拿着草稿，点「保存」才走这里，所以只会有一次通知与一次落盘。
  /// 组 id 以传入的为准（编辑页不会新增 / 删除组），折叠状态里指向已不存在的组会被清掉。
  void applyEdit(String collectionId, List<CollectionGroup> groups) {
    _replace(collectionId, (c) {
      final ids = <String>{for (final g in groups) g.id};
      return c.copyWith(
        groups: groups,
        collapsedGroupIds: <String>{
          for (final id in c.collapsedGroupIds)
            if (ids.contains(id)) id,
        },
      );
    });
  }

  /// 批量移出（内页选择模式用）。只动结构，进度与追帖一律不动。
  void removeEntries(String collectionId, Set<String> tids) {
    if (tids.isEmpty) return;
    _replace(collectionId, (c) => c.copyWith(
          groups: <CollectionGroup>[
            for (final g in c.groups)
              g.copyWith(
                entries: <CollectionEntry>[
                  for (final e in g.entries)
                    if (!tids.contains(e.tid)) e,
                ],
              ),
          ],
        ));
    _invalid.remove(collectionId);
  }

  /* --------------------------- 失效（运行期） --------------------------- */

  /// 写入失效判定结果（不落盘）。判定来源是「这个 tid 在本地打不开」。
  void setInvalid(String collectionId, String tid, bool invalid) {
    final set = _invalid.putIfAbsent(collectionId, () => <String>{});
    final changed = invalid ? set.add(tid) : set.remove(tid);
    if (!changed) return;
    notifyListeners();
  }

  void replaceInvalid(String collectionId, Set<String> tids) {
    final old = _invalid[collectionId] ?? const <String>{};
    if (setEquals(old, tids)) return;
    if (tids.isEmpty) {
      _invalid.remove(collectionId);
    } else {
      _invalid[collectionId] = <String>{...tids};
    }
    notifyListeners();
  }
}

/* ------------------------------ 展示口径 ------------------------------ */

/// 条目在合集里的阅读状态。
enum CollectionEntryState { unread, reading, read, finished, invalid }

/// 合集 / 条目的展示用汇总：文案口径集中在这里，界面不自己拼。
///
/// 进度全部读 [ForumTrackStore]：合集不存第二套进度。
class CollectionSummary {
  CollectionSummary._({
    required this.collection,
    required this.total,
    required this.invalidCount,
    required this.lastEntry,
    required this.lastPercent,
    required this.states,
  });

  final Collection collection;
  final int total;
  final int invalidCount;

  /// 合集内最近读的那条（按 `lastReadAt`）。没有任何阅读记录时为 null。
  final CollectionEntry? lastEntry;
  final double lastPercent;

  /// tid → 状态。
  final Map<String, CollectionEntryState> states;

  factory CollectionSummary.of(
    Collection collection, {
    ForumTrackStore? tracks,
    Set<String>? invalid,
  }) {
    final store = tracks ?? ForumTrackStore.instance;
    final bad = invalid ?? ForumCollectionStore.instance.invalidOf(collection.id);
    final states = <String, CollectionEntryState>{};
    CollectionEntry? last;
    var lastAt = 0;
    var lastPercent = 0.0;

    for (final entry in collection.flatEntries) {
      if (bad.contains(entry.tid)) {
        states[entry.tid] = CollectionEntryState.invalid;
        continue;
      }
      final record = store.recordOf(entry.tid);
      final percent = _percentOf(record);
      states[entry.tid] = percent >= 1.0
          ? CollectionEntryState.finished
          : (percent > 0
              ? CollectionEntryState.reading
              : (_hasFloorProgress(record)
                  ? CollectionEntryState.read
                  : CollectionEntryState.unread));
      final at = record?.lastReadAt ?? 0;
      if (at > lastAt) {
        lastAt = at;
        last = entry;
        lastPercent = percent;
      }
    }

    return CollectionSummary._(
      collection: collection,
      total: collection.entryCount,
      invalidCount: bad.length,
      lastEntry: last,
      lastPercent: lastPercent,
      states: states,
    );
  }

  /// 普通帖子页读过（只有楼层进度，没有章百分比）。
  /// 合集的条目状态不能只看 [ForumTrackRecord.readerPercent]：
  /// 从合集点进普通帖子写的是 lastFloor / lastPage，章百分比一直是 0，
  /// 那样会一边显示「读到 X」一边显示「未读」。
  static bool _hasFloorProgress(ForumTrackRecord? record) =>
      record != null && (record.lastFloor > 0 || record.lastPage > 0);

  static double _percentOf(ForumTrackRecord? record) {
    if (record == null) return 0;
    final p = record.readerPercent;
    if (!p.isFinite) return 0;
    return p.clamp(0.0, 1.0).toDouble();
  }

  /// 条目显示名：自定义标题 → 帖子标题 → `第 N 条`。
  String displayName(CollectionEntry entry) {
    if (entry.title.trim().isNotEmpty) return entry.title.trim();
    final title = ForumTrackStore.instance.recordOf(entry.tid)?.title ?? '';
    if (title.trim().isNotEmpty) return title.trim();
    final index = collection.flatEntries.indexWhere((e) => e.tid == entry.tid);
    return '第 ${index < 0 ? 1 : index + 1} 条';
  }

  /// 合集行副行。
  ///
  /// `空合集` / `共 N 条 · 全部失效` / `共 N 条 · 还没开始读` /
  /// `共 N 条 · 读到 X`，部分失效时追加 ` · M 条失效`。
  String get subtitle {
    if (total == 0) return '空合集';
    if (invalidCount >= total) return '共 $total 条 · 全部失效';
    final base = lastEntry == null
        ? '共 $total 条 · 还没开始读'
        : '共 $total 条 · 读到 ${displayName(lastEntry!)}';
    return invalidCount > 0 ? '$base · $invalidCount 条失效' : base;
  }

  CollectionEntryState stateOf(String tid) =>
      states[tid] ?? CollectionEntryState.unread;

  /// 条目右位文案：`已看完` / `读到 nn%` / `未读` / `失效`。
  String stateText(String tid) {
    switch (stateOf(tid)) {
      case CollectionEntryState.invalid:
        return '失效';
      case CollectionEntryState.finished:
        return '已看完';
      case CollectionEntryState.reading:
        final record = ForumTrackStore.instance.recordOf(tid);
        final percent = (_percentOf(record) * 100).floor();
        return '读到 ${percent.clamp(1, 99)}%';
      case CollectionEntryState.read:
        // 只有楼层进度、拿不到百分比：不编数字，也不写「未读」。
        return '已读';
      case CollectionEntryState.unread:
        return '未读';
    }
  }
}
