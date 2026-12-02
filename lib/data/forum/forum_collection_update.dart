/// 合集「检查更新」：按合集里的更新规则各搜一次，把**不在合集里**的帖子列出来。
///
/// 能力边界（别扩大）：
/// - 只有手动触发，没有后台、没有定时、没有进入合集自动跑；
/// - 判新只有一个判据：`tid` 不在合集已有 tid 集合里 + 规则过滤通过。
///   不看发布时间（站点默认排序是越往后越旧）；多翻几页只提高漏收的召回，
///   不改变判据，也不引入时间窗口；
/// - 每条规则最多翻 [kCollectionUpdateMaxPages] 页，到末页提前停；第 N 页失败只停
///   这条规则，已经收下的候选照用（不整条丢掉）；
/// - 检查不写库：先返回候选，用户在结果弹层里勾完，才由
///   [applyUpdateCandidates] 落进分组；
/// - 不给新条目探活：帖子被删要等用户点进详情才由既有失效判定发现。
///
/// 与 [CollectionDeltaChecker] 的关系：**不复用**。`CollectionDelta{tid,title}`
/// 带不了目标组、规则来源与目标缺失标记，强塞字段等于把那个占位接口改造成
/// 别的东西。那边继续空实现，别删。
library;

import 'dart:convert';

import '../http.dart' show YmHttpError;
import 'forum_api.dart' show fetchForumThreadHtml;
import 'forum_collection.dart';
import 'forum_collection_source.dart';
import 'forum_external_source.dart';
import 'forum_models.dart';
import 'forum_search.dart';

/// 一条规则最多翻几页搜索结果。
///
/// 第 1 页只有 20 条，命中很多的规则（长篇连载、通用关键词）会把真正没收录的
/// 旧帖挤到后面。翻页走同一个 `searchid`，不重新发起搜索，只受论坛通道的
/// 400ms 单车道约束（搜索页那层 10.5 秒冷却不适用）。5 页 = 最多 100 条。
const int kCollectionUpdateMaxPages = 5;

/// 一条待加入的候选。
class CollectionUpdateCandidate {
  const CollectionUpdateCandidate({
    required this.tid,
    required this.title,
    required this.ruleKeyword,
    this.targetGroupId,
    this.targetMissing = false,
    this.fromSource = false,
  });

  final String tid;
  final String title;

  /// 命中的规则目标组（已校验存在性）；null = 第一个组。
  final String? targetGroupId;

  /// 结果页展示「命中『关键词』」。
  final String ruleKeyword;

  /// 规则原本指向的组已经不在了，落第一个组。
  final bool targetMissing;

  /// 候选来自更新源帖子（与搜索规则是两条路）。
  final bool fromSource;
}

/// 一次检查的结果。
class CollectionUpdateResult {
  const CollectionUpdateResult({
    this.candidates = const <CollectionUpdateCandidate>[],
    this.rulesRun = 0,
    this.rulesFailed = 0,
    this.sourceFailed = false,
    this.sourceFingerprint,
    this.errorCode,
  });

  final List<CollectionUpdateCandidate> candidates;
  final int rulesRun;
  final int rulesFailed;

  /// 来源路（更新源帖子）这次抓取 / 解析失败。
  final bool sourceFailed;

  /// 来源路这次读到的 JSON 指纹（没配源 / 失败 = null）。
  /// 页面在 apply / cancel 之后拿它决定要不要前移「已消化版本」。
  final String? sourceFingerprint;

  /// `WAF` / `LOGIN_REQUIRED` / `SEARCH_FORM` / `SEARCH_LOCATION` /
  /// `SOURCE_MISSING` / `NETWORK` …
  /// 只在「一条候选都没拿到、且有失败」时给出——那时不能报「已是最新」。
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
  ///
  /// [shouldStop] 返回 true 时不再发起新的请求（每条规则开始前、每一页请求前各查
  /// 一次），已收下的候选随结果一起返回；调用方若在取消，直接丢掉这份结果。
  Future<CollectionUpdateResult> check(
    Collection collection, {
    void Function(int done, int total)? onProgress,
    bool Function()? shouldStop,
  });
}

/// 默认实现：来源先跑，规则串行在后，一条失败不影响后面的路。
class ForumCollectionUpdateChecker implements CollectionUpdateChecker {
  ForumCollectionUpdateChecker({
    CollectionUpdateSearcher? searcher,
    Future<String> Function(String tid)? sourceHtmlFetcher,
    Future<String> Function(String url)? externalHtmlFetcher,
  })  : _searcher = searcher ?? ForumSearchSearcher(),
        _sourceHtmlFetcher = sourceHtmlFetcher ?? fetchForumThreadHtml,
        _externalHtmlFetcher =
            externalHtmlFetcher ?? fetchExternalSourceHtml;

  final CollectionUpdateSearcher _searcher;

  /// 更新源原文。论坛 tid 走 [fetchForumThreadHtml]（登录态 + 单车道），
  /// `http(s)://` 开头的走 [fetchExternalSourceHtml]（无登录态，也不节流）。
  /// 测试直接喂假 HTML。
  final Future<String> Function(String tid) _sourceHtmlFetcher;
  final Future<String> Function(String url) _externalHtmlFetcher;

  /// 按源的形态选抓取路径：绝对链接走站外，其余当论坛 tid。
  Future<String> _fetchSource(String source) => isExternalSourceUrl(source)
      ? _externalHtmlFetcher(source)
      : _sourceHtmlFetcher(source);

  @override
  Future<CollectionUpdateResult> check(
    Collection collection, {
    void Function(int done, int total)? onProgress,
    bool Function()? shouldStop,
  }) async {
    final rules = collection.updateRules;
    final sourceTid = collection.updateSourceTid.trim();
    final hasSource = sourceTid.isNotEmpty;
    if (rules.isEmpty && !hasSource) return const CollectionUpdateResult();
    bool stop() => shouldStop?.call() ?? false;
    if (stop()) return const CollectionUpdateResult();

    final total = rules.length + (hasSource ? 1 : 0);
    final known = <String>{for (final e in collection.flatEntries) e.tid};
    final claimed = <String>{};
    final firstGroupId =
        collection.groups.isEmpty ? null : collection.groups.first.id;
    final groupIds = <String>{for (final g in collection.groups) g.id};

    final out = <CollectionUpdateCandidate>[];
    var rulesFailed = 0;
    var failed = 0;
    String? firstError;
    String? sourceFingerprint;
    var sourceFailed = false;
    var done = 0;

    // 来源先跑（页面顺序：来源卡在规则之上）。失败只记一路，不打断规则。
    if (hasSource) {
      done++;
      onProgress?.call(done, total);
      try {
        final html = await _fetchSource(sourceTid);
        final jsonText = extractCollectionJson(html);
        if (jsonText == null) throw const _SourceMissing();
        final fingerprint = sourceJsonFingerprint(jsonText);
        sourceFingerprint = fingerprint;
        // 指纹没变 = 这份内容已经消化过，跳过解析。
        if (fingerprint != collection.sourceFingerprint) {
          final json = jsonDecode(jsonText);
          if (json is! Map<String, Object?>) throw const _SourceMissing();
          final upstream = const YamiboCollectionCodec().decode(json);
          for (final entry in upstream.flatEntries) {
            if (entry.tid.isEmpty) continue;
            if (known.contains(entry.tid) || claimed.contains(entry.tid)) {
              continue;
            }
            claimed.add(entry.tid);
            final groupName = upstream.groupOfEntry(entry.tid)?.name ?? '';
            final mapped = ymGroupIdOfName(collection.groups, groupName);
            out.add(CollectionUpdateCandidate(
              tid: entry.tid,
              title: entry.title,
              ruleKeyword: '',
              targetGroupId: mapped ?? firstGroupId,
              fromSource: true,
            ));
          }
        }
      } catch (error) {
        sourceFailed = true;
        failed++;
        firstError ??= _errorCodeOf(error);
      }
    }

    for (var i = 0; i < rules.length; i++) {
      if (stop()) break;
      final rule = rules[i];
      onProgress?.call(done + i + 1, total);
      final missing =
          rule.targetGroupId != null && !groupIds.contains(rule.targetGroupId);
      final ForumSearchSession session;
      try {
        session = await _searcher.start(rule.keyword);
      } catch (error) {
        // 单条规则失败（WAF / 登录失效 / 表单抓不到 / 网络）不打断后续规则。
        rulesFailed++;
        failed++;
        firstError ??= _errorCodeOf(error);
        continue;
      }
      for (var page = 1; page <= kCollectionUpdateMaxPages; page++) {
        if (stop()) break;
        final ForumSearchResults results;
        try {
          results = await _searcher.page(session, page);
        } catch (error) {
          // 翻到第 N 页失败：这条规则到此为止，**已经收下的候选照用**——
          // 半路被拦不该把前面几页的成果一起丢掉。
          rulesFailed++;
          failed++;
          firstError ??= _errorCodeOf(error);
          break;
        }
        for (final item in results.items) {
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
        // 末页没有「下一页」就不用再发请求了，不必凑满页数上限。
        if (!results.hasNext) break;
      }
    }

    return CollectionUpdateResult(
      candidates: out,
      rulesRun: rules.length,
      rulesFailed: rulesFailed,
      sourceFailed: sourceFailed,
      sourceFingerprint: sourceFingerprint,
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
    if (error is _SourceMissing || error is FormatException) {
      return 'SOURCE_MISSING';
    }
    if (error is YmHttpError) {
      final code = error.code;
      if (code != null && code.isNotEmpty) return code;
    }
    return 'NETWORK';
  }
}

/// 来源帖里认不出 / 解析不了合集数据。带上明确错误码，界面给专门提示。
class _SourceMissing implements Exception {
  const _SourceMissing();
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
