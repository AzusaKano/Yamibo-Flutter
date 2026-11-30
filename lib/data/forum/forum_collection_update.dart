/// 合集「检查更新」：按合集里的更新规则各搜一次，把**不在合集里**的帖子列出来。
///
/// 能力边界（别扩大）：
/// - 只有手动触发，没有后台、没有定时、没有进入合集自动跑；
/// - 判新只有一个判据：`tid` 不在合集已有 tid 集合里 + 规则过滤通过。
///   不看发布时间（搜索结果第 1 页已是最新倒序，够用）；
/// - 只取搜索结果第 1 页，不翻页；
/// - 检查不写库：先返回候选，用户在结果弹层里勾完，才由
///   [applyUpdateCandidates] 落进分组；
/// - 不给新条目探活：帖子被删要等用户点进详情才由既有失效判定发现。
///
/// 与 [CollectionDeltaChecker] 的关系：**不复用**。`CollectionDelta{tid,title}`
/// 带不了目标组、规则来源与目标缺失标记，强塞字段等于把那个占位接口改造成
/// 别的东西。那边继续空实现，别删。
library;

import '../http.dart' show YmHttpError;
import 'forum_collection.dart';
import 'forum_models.dart';
import 'forum_search.dart';

/// 一条待加入的候选。
class CollectionUpdateCandidate {
  const CollectionUpdateCandidate({
    required this.tid,
    required this.title,
    required this.ruleKeyword,
    this.targetGroupId,
    this.targetMissing = false,
  });

  final String tid;
  final String title;

  /// 命中的规则目标组（已校验存在性）；null = 第一个组。
  final String? targetGroupId;

  /// 结果页展示「命中『关键词』」。
  final String ruleKeyword;

  /// 规则原本指向的组已经不在了，落第一个组。
  final bool targetMissing;
}

/// 一次检查的结果。
class CollectionUpdateResult {
  const CollectionUpdateResult({
    this.candidates = const <CollectionUpdateCandidate>[],
    this.rulesRun = 0,
    this.rulesFailed = 0,
    this.errorCode,
  });

  final List<CollectionUpdateCandidate> candidates;
  final int rulesRun;
  final int rulesFailed;

  /// `WAF` / `LOGIN_REQUIRED` / `SEARCH_FORM` / `SEARCH_LOCATION` / `NETWORK` …
  /// 只在「一条候选都没拿到、且有规则失败」时给出——那时不能报「已是最新」。
  final String? errorCode;

  bool get isEmpty => candidates.isEmpty;
}

/// 搜索的两步：起会话 + 取第 N 页。
///
/// 抽成接口只为测试能喂假 HTML——[ForumSearchClient.start] 会真的 POST 搜索表单，
/// 单测不碰网络。生产实现就是 [ForumSearchSearcher]。
abstract class CollectionUpdateSearcher {
  Future<ForumSearchSession> start(String keyword);

  Future<ForumSearchResults> page(ForumSearchSession session, int page);
}

/// 真机实现：直接转发给 [ForumSearchClient]（冷却在那边，这里不叠定时器）。
class ForumSearchSearcher implements CollectionUpdateSearcher {
  ForumSearchSearcher({ForumSearchClient? client})
      : _client = client ?? ForumSearchClient();

  final ForumSearchClient _client;

  @override
  Future<ForumSearchSession> start(String keyword) => _client.start(keyword);

  @override
  Future<ForumSearchResults> page(ForumSearchSession session, int page) =>
      _client.page(session, page);
}

abstract class CollectionUpdateChecker {
  /// [collection] 没有规则时**一个请求都不发**，直接返回空结果。
  Future<CollectionUpdateResult> check(
    Collection collection, {
    void Function(int done, int total)? onProgress,
  });
}

/// 默认实现：规则串行跑，一条失败不影响后面。
class ForumCollectionUpdateChecker implements CollectionUpdateChecker {
  ForumCollectionUpdateChecker({CollectionUpdateSearcher? searcher})
      : _searcher = searcher ?? ForumSearchSearcher();

  final CollectionUpdateSearcher _searcher;

  @override
  Future<CollectionUpdateResult> check(
    Collection collection, {
    void Function(int done, int total)? onProgress,
  }) async {
    final rules = collection.updateRules;
    if (rules.isEmpty) return const CollectionUpdateResult();

    final known = <String>{for (final e in collection.flatEntries) e.tid};
    final claimed = <String>{};
    final firstGroupId =
        collection.groups.isEmpty ? null : collection.groups.first.id;
    final groupIds = <String>{for (final g in collection.groups) g.id};

    final out = <CollectionUpdateCandidate>[];
    var failed = 0;
    String? firstError;

    for (var i = 0; i < rules.length; i++) {
      final rule = rules[i];
      onProgress?.call(i + 1, rules.length);
      try {
        final session = await _searcher.start(rule.keyword);
        final page1 = await _searcher.page(session, 1);
        final missing =
            rule.targetGroupId != null && !groupIds.contains(rule.targetGroupId);
        for (final item in page1.items) {
          if (item.tid.isEmpty) continue;
          // 一条 tid 只归第一条命中它的规则：后面的规则跳过已认领的。
          if (known.contains(item.tid) || claimed.contains(item.tid)) continue;
          if (_blockedByKeyword(rule, item.title)) continue;
          if (rule.chaptersOnly && !ymHasChapterNumber(item.title)) continue;
          final author = rule.authorName.trim();
          if (author.isNotEmpty && author != item.authorName.trim()) continue;
          claimed.add(item.tid);
          out.add(CollectionUpdateCandidate(
            tid: item.tid,
            title: item.title,
            ruleKeyword: rule.keyword,
            targetGroupId:
                missing ? firstGroupId : (rule.targetGroupId ?? firstGroupId),
            targetMissing: missing,
          ));
        }
      } catch (error) {
        // 单条规则失败（WAF / 登录失效 / 表单抓不到 / 网络）不打断后续规则。
        failed++;
        firstError ??= _errorCodeOf(error);
      }
    }

    return CollectionUpdateResult(
      candidates: out,
      rulesRun: rules.length,
      rulesFailed: failed,
      // 一条都没拿到又确实失败过 → 给错误码，界面不能报「已是最新」。
      errorCode: out.isEmpty && failed > 0 ? firstError : null,
    );
  }

  bool _blockedByKeyword(UpdateRule rule, String title) {
    for (final word in rule.exclude) {
      if (word.trim().isNotEmpty && title.contains(word.trim())) return true;
    }
    return false;
  }

  String _errorCodeOf(Object error) {
    if (error is YmHttpError) {
      final code = error.code;
      if (code != null && code.isNotEmpty) return code;
    }
    return 'NETWORK';
  }
}

/// 把勾中的候选落进分组，返回**实际**加入的条数（已在合集中的跳过）。
///
/// 落组最前还是末尾由合集自己的 `newEntryAtFront` 决定；同一目标组的候选
/// **整块一次插入**，批内顺序与候选顺序一致（逐条 insert(0) 会倒序）。
/// 不重排、不改序号规则、不动封面。
int applyUpdateCandidates(
  String collectionId,
  List<CollectionUpdateCandidate> picked,
) {
  // 按目标组归堆，保留候选顺序；组间顺序按首次出现。
  final byGroup = <String?, List<CollectionEntry>>{};
  for (final candidate in picked) {
    byGroup.putIfAbsent(candidate.targetGroupId, () => <CollectionEntry>[]).add(
          CollectionEntry(tid: candidate.tid, title: candidate.title),
        );
  }
  var added = 0;
  for (final group in byGroup.entries) {
    added += ForumCollectionStore.instance.addEntries(
      collectionId: collectionId,
      entries: group.value,
      groupId: group.key,
    );
  }
  return added;
}
