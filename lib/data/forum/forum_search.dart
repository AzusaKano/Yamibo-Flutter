/// 全站搜索的取数层（A 路径：全原生）。
///
/// 口径（2026-11-28 真机探针核实，`tool/forum_search_probe_result.txt` 末节）：
/// - 搜索是**会话式**的：POST `search.php?mod=forum` → 302 → `Location` 里带
///   `searchid`，结果页只能按这个 `searchid` 取，URL 带关键词直出不成立；
/// - `Location` 是**相对地址**（`search.php?mod=forum&searchid=N&…`，无前导斜杠），
///   必须补 `/` 再交给 [ForumHttp]，否则主机名会被拼成 `bbs.yamibo.comsearch.php`；
/// - 表单字段**运行时抓**，不硬编码：2026-11-28 实抓为
///   `formhash` / `srhfid` / `srchtxt` / `searchsubmit`；
/// - 翻页只带 `searchid` + `page`，不再 POST。
///
/// 结果页 HTML 的来源抽成 [ForumSearchResultSource]：本期只有原生实现，
/// 网页壳取 HTML 的实现（B 路径）留作备用切换点，界面层不直接摸 [ForumHttp]。
library;

import '../http.dart' show YmHttpError;
import 'forum_http.dart';
import 'forum_models.dart';
import 'forum_parser.dart';

/// 结果页 HTML 的来源。切 B 路径时只换这一个实现类。
abstract class ForumSearchResultSource {
  Future<String> fetchResultHtml(ForumSearchSession session, int page);
}

/// A 路径实现：直接走论坛唯一网络出口。
class NativeForumSearchSource implements ForumSearchResultSource {
  const NativeForumSearchSource();

  @override
  Future<String> fetchResultHtml(ForumSearchSession session, int page) async {
    final path = pagePath(session, page);
    final res = await ForumHttp.instance.request(path);
    return res.body;
  }
}

/// 结果页路径：首页用 `Location` 原样，第 N 页追加 `&page=N`。
///
/// 不重排参数：站点靠 `searchid` 认会话，参数顺序无关，改动顺序只是多一处出错可能。
String pagePath(ForumSearchSession session, int page) {
  final base = session.resultPath;
  if (page <= 1) return base;
  final sep = base.contains('?') ? '&' : '?';
  return '$base${sep}page=$page';
}

/// 搜索客户端：`start` 建会话，`page` 按会话翻页。
class ForumSearchClient {
  ForumSearchClient({ForumSearchResultSource? source})
      : _source = source ?? const NativeForumSearchSource();

  final ForumSearchResultSource _source;

  /// 表单页路径。`srhfid` 的版内搜索本期只留接口、界面不做。
  static const String _formPath = '/search.php?mod=forum&mobile=2';
  static const String _postPath = '/search.php?mod=forum';

  /// 建会话：抓表单 → POST → 从 `Location` 取 `searchid`。
  ///
  /// 抓不到 `formhash` 就抛 `SEARCH_FORM`（界面给「搜索暂时不可用 + 去网页版」），
  /// **不猜字段**；302 落到登录页抛 `LOGIN_REQUIRED`。
  Future<ForumSearchSession> start(String keyword, {String? srhfid}) async {
    final form = await ForumHttp.instance.request(
      _formPath,
      referer: '$kForumBase/forum.php?mobile=2',
    );
    final fields = searchFormFields(form.body);
    final formhash = fields['formhash'] ?? '';
    if (formhash.isEmpty) {
      throw YmHttpError('搜索暂时不可用', code: 'SEARCH_FORM');
    }
    fields['srchtxt'] = keyword;
    // 表单里就叫 searchsubmit，站点认的值是 yes（不是 true）
    if (fields.containsKey('searchsubmit')) fields['searchsubmit'] = 'yes';
    if (srhfid != null && srhfid.isNotEmpty) {
      // 表单字段名实抓是 srhfid；历史 POST 也接受 srchfid。跟随表单，不另生一套。
      if (fields.containsKey('srhfid')) {
        fields['srhfid'] = srhfid;
      } else {
        fields['srchfid'] = srhfid;
      }
    }

    final res = await ForumHttp.instance.requestForm(
      _postPath,
      fields,
      referer: '$kForumBase/search.php?mod=forum&mobile=2',
    );
    final loc = res.location ?? '';
    if (loc.contains('mod=logging') || loc.contains('member.php')) {
      throw YmHttpError('需要登录后才能使用', code: 'LOGIN_REQUIRED', status: res.status);
    }
    final m = RegExp(r'searchid=(\d+)').firstMatch(loc);
    if (m == null) {
      throw YmHttpError('搜索没有返回结果页', code: 'SEARCH_LOCATION', status: res.status);
    }
    return ForumSearchSession(
      searchId: m.group(1)!,
      keyword: keyword,
      resultPath: normalizeResultPath(loc),
    );
  }

  /// 取第 [page] 页并解析。
  Future<ForumSearchResults> page(ForumSearchSession session, int page) async {
    final html = await _source.fetchResultHtml(session, page);
    // 挑战页会被通道识别成人话报错（WAF）；这里再兜一层空壳，别把挑战页
    // 喂给解析器（历史上「解析出来全是垃圾」就是这么来的）
    if (isForumWafChallenge(200, html)) {
      throw YmHttpError('论坛正在安全验证，约 30 秒后再试', code: 'WAF', status: 200);
    }
    return parseForumSearchList(html, page: page);
  }
}

/// `Location` → 可直接交给 [ForumHttp] 的路径。
///
/// 站点给的是相对地址，必须补前导斜杠；已经是绝对地址的剥掉域名。
String normalizeResultPath(String location) {
  var path = location.trim();
  if (path.startsWith(kForumBase)) {
    path = path.substring(kForumBase.length);
  } else {
    final parsed = Uri.tryParse(path);
    if (parsed != null && parsed.hasScheme && parsed.host.isNotEmpty) {
      path = parsed.path + (parsed.hasQuery ? '?${parsed.query}' : '');
    }
  }
  if (path.isEmpty) return path;
  return path.startsWith('/') ? path : '/$path';
}

/// 从搜索表单页里抓可提交字段（`name → value`），**运行时读、不硬编码**。
///
/// 只取搜索那个表单（`action` 含 `search.php`）：页面上还有登录 / 快捷回复等
/// 别的表单，混进来会带出无关字段。`type=submit` 且没有 `value` 的按钮跳过。
Map<String, String> searchFormFields(String html) {
  final fields = <String, String>{};
  String? body;
  for (final m in RegExp(r'<form\b([^>]*)>([\s\S]*?)</form>').allMatches(html)) {
    if ((m.group(1) ?? '').contains('search.php')) {
      body = m.group(2);
      break;
    }
  }
  if (body == null) return fields;
  for (final m in RegExp(r'<(input|textarea)\b([^>]*)>').allMatches(body)) {
    final attrs = m.group(2) ?? '';
    final name = _attr(attrs, 'name');
    if (name.isEmpty) continue;
    fields[name] = _attr(attrs, 'value');
  }
  return fields;
}

/// 取标签里的属性值（`name="x"` / `name='x'` / `name=x` 三种写法都认）。
String _attr(String attrs, String name) {
  final m = RegExp('$name\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\'|([^\\s>]+))').firstMatch(attrs);
  if (m == null) return '';
  return m.group(1) ?? m.group(2) ?? m.group(3) ?? '';
}
