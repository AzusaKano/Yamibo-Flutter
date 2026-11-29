import 'forum_api.dart';
import 'forum_parser.dart';
import '../http.dart';

/// 合集条目的失效判定：**真的去打一次这个 tid**，不看「在不在已知集合里」。
///
/// 三档语义：
/// - [CollectionProbeStatus.valid]：拿到帖子标题，条目有效（标题顺手回填）；
/// - [CollectionProbeStatus.invalid]：站点明确说打不开（帖子不存在 / 无权限），
///   界面灰显并给「重试」；
/// - [CollectionProbeStatus.unknown]：网络失败、超时、WAF 拦截 —— **不改状态**，
///   否则断网一次就把整部合集刷成失效。
enum CollectionProbeStatus { valid, invalid, unknown }

class CollectionProbeResult {
  const CollectionProbeResult({
    required this.status,
    this.title = '',
    this.boardName = '',
    this.message = '',
  });

  const CollectionProbeResult.valid({
    required this.title,
    this.boardName = '',
  })  : status = CollectionProbeStatus.valid,
        message = '';

  CollectionProbeResult.invalid(this.message)
      : status = CollectionProbeStatus.invalid,
        title = '',
        boardName = '';

  CollectionProbeResult.unknown(this.message)
      : status = CollectionProbeStatus.unknown,
        title = '',
        boardName = '';

  final CollectionProbeStatus status;
  final String title;
  final String boardName;
  final String message;
}

/// 探一条 tid。只取第 1 页、不写缓存、不改任何 store。
Future<CollectionProbeResult> probeCollectionTid(String tid) async {
  if (tid.isEmpty) return CollectionProbeResult.invalid('没有 tid');
  try {
    final html = await fetchForumThreadHtml(tid);
    final siteMessage = forumSiteMessage(html);
    if (siteMessage != null) return CollectionProbeResult.invalid(siteMessage);
    final data = parseThreadPage(html, tid: tid, page: 1);
    if (data.title.isEmpty) {
      return CollectionProbeResult.invalid('没能读到这个帖子');
    }
    return CollectionProbeResult.valid(
      title: data.title,
      boardName: data.boardName,
    );
  } on YmHttpError catch (e) {
    // 站点给的确定结论：没有这个帖 / 游客无权限。
    if (e.code == 'SITE_MESSAGE' || e.code == 'LOGIN_REQUIRED') {
      return CollectionProbeResult.invalid(e.message);
    }
    // 网络、HTTP、被取消 → 不知道，不当失效。
    return CollectionProbeResult.unknown(e.message);
  } catch (e) {
    return CollectionProbeResult.unknown('$e');
  }
}

/// 批量判定：并发 [concurrency] 条，返回 tid → 结论。
///
/// 一次探测同时拿到「打不开」与「标题」两个结果，调用方不要为同一批 tid
/// 再探一遍。结论是 unknown 的条目保持原状态等下次重试。
Future<Map<String, CollectionProbeResult>> probeCollectionAll(
  List<String> tids, {
  int concurrency = 4,
}) async {
  final results = <String, CollectionProbeResult>{};
  if (tids.isEmpty) return results;
  var cursor = 0;

  Future<void> worker() async {
    while (cursor < tids.length) {
      final tid = tids[cursor++];
      results[tid] = await probeCollectionTid(tid);
    }
  }

  final workers = concurrency < tids.length ? concurrency : tids.length;
  await Future.wait(<Future<void>>[for (var i = 0; i < workers; i++) worker()]);
  return results;
}

/// 只要「确认失效」的 tid 集合。unknown 既不进失效，也不算有效。
Future<Set<String>> probeCollectionInvalid(
  List<String> tids, {
  int concurrency = 4,
}) async {
  final results = await probeCollectionAll(tids, concurrency: concurrency);
  return <String>{
    for (final e in results.entries)
      if (e.value.status == CollectionProbeStatus.invalid) e.key,
  };
}
