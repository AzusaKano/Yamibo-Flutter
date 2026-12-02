/// 论坛唯一网络出口（只连 bbs.yamibo.com），与阅读侧 `http.dart` 完全两套：
///
/// - 域名 `bbs` + **移动 UA**：站点按 UA 返两套模板，解析器只认 `mobile=2` 那套
///   （阅读侧强制 PC UA，别把这套头复制过去）；
/// - Cookie 罐独立（`ForumSession`，前缀 `EeqY_2132_`；www 的 PHPSESSID 论坛不认）；
/// - 间隔 400ms、并发 1（论坛页面重，先按最保守节奏走）；
/// - 图片另见各取数方：论坛附件必须带论坛侧 `Referer`（见 [forumImageHeaders]），
///   漫画图正好相反（带才 403）——两套规则分开放，**不做全局默认头**。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../http.dart' show YmDebugRequest, YmHttpError;
import '../native_bridge.dart' show YmNative;
import 'forum_auth.dart';

const String kForumBase = 'https://bbs.yamibo.com';

/// 论坛图请求头（Referer + 移动 UA + 论坛罐 Cookie）。
///
/// 放在数据层而不是控件层：2026-11-24 起论坛离线下载也要拉图（下载队列在
/// `data/`），控件层不能反向成为数据层的依赖。
/// 图片请求须与页面请求带同一套头（Referer / UA / Cookie 三者一致），只带
/// Referer 会被站点重定向循环拒掉——2026-11-15 真机诊断即为此。Cookie 只发往
/// bbs 域，来源 = 论坛罐（含登录凭据与挑战层凭据）。
/// 渲染侧与下载侧共用这一份，同 url + 同头 = 同一条缓存流。
Map<String, String> forumImageHeaders() => <String, String>{
  HttpHeaders.refererHeader: '$kForumBase/',
  HttpHeaders.userAgentHeader: kForumMobileUa,
  if (ForumSession.cookieHeader() != null)
    HttpHeaders.cookieHeader: ForumSession.cookieHeader()!,
};

/// 移动 UA。与阅读侧 `kYmPcUa` 相反：论坛解析器只认手机模板。
const String kForumMobileUa =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Mobile Safari/537.36';

/// 论坛响应快照。[location] 是 3xx 的 `Location`（搜索 POST 靠它拿结果页地址）。
class ForumRawResponse {
  const ForumRawResponse({required this.status, required this.body, this.location});
  final int status;
  final String body;
  final String? location;
}

/// 测试桩响应（[ForumHttp.debugTransport]）。字段与真实响应对齐，缺省即「没有」。
class ForumStubResponse {
  const ForumStubResponse(
    this.status,
    this.body, {
    this.headers = const <String, String>{},
    this.setCookie = const <String>[],
    this.location,
  });

  final int status;
  final String body;

  /// 响应头，小写名（同 [_IsoResponse.headers]）。
  final Map<String, String> headers;
  final List<String> setCookie;
  final String? location;
}

/// isolate 里的请求描述与结果（不携带闭包 / 单例状态，可跨 isolate 传递）。
class _IsoRequest {
  const _IsoRequest({
    required this.method,
    required this.url,
    required this.timeout,
    required this.headers,
    this.body,
  });
  final String method;
  final String url;
  final Duration timeout;
  final Map<String, String> headers;
  final List<int>? body;
}

class _IsoResponse {
  const _IsoResponse({
    required this.status,
    required this.body,
    required this.setCookie,
    required this.headers,
    this.location,
  });
  final int status;
  final String body;
  final List<String> setCookie;

  /// 诊断用：只挑几个定性非 2xx 时有用的响应头（小写名 → 值）。
  final Map<String, String> headers;
  final String? location;
}

/// 非 2xx 时值得记下来的响应头：谁在前台（`server`）、哪次边缘事件（`cf-ray`）、
/// 是不是被防护层接管（`cf-mitigated`）、以及站点自己给的提示。
const List<String> _kDiagHeaderNames = <String>[
  'server',
  'cf-ray',
  'cf-mitigated',
  'cf-cache-status',
  'content-type',
  'content-length',
  'x-powered-by',
  'x-tengine-error',
  'location',
  'retry-after',
];

Future<_IsoResponse> _isoSend(_IsoRequest r) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 12)
    ..autoUncompress = true;
  try {
    final req = await client.openUrl(r.method, Uri.parse(r.url)).timeout(r.timeout);
    req.followRedirects = false;
    r.headers.forEach(req.headers.set);
    final body = r.body;
    if (body != null) {
      req.contentLength = body.length;
      req.add(body);
    }
    final res = await req.close().timeout(r.timeout);
    final bytes = await res
        .fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk))
        .timeout(r.timeout);
    final picked = <String, String>{};
    for (final name in _kDiagHeaderNames) {
      final v = res.headers.value(name);
      if (v != null) picked[name] = v;
    }
    return _IsoResponse(
      status: res.statusCode,
      body: utf8.decode(bytes, allowMalformed: true),
      setCookie: res.headers[HttpHeaders.setCookieHeader] ?? const <String>[],
      headers: picked,
      location: res.headers.value(HttpHeaders.locationHeader),
    );
  } finally {
    client.close(force: true);
  }
}

/// 站点的挑战层响应，两种形态都只做识别 + 人话报错：
///
/// - 405 形态：**状态码即判据**。防护层接管请求时走 405。此前还要求响应体里带
///   `__noxexpire` / `/nox_` / `gangplank_`——那是「今天恰好是这个模板」的巧合，
///   站点换一版挑战页就会退化成「站点返回 405」这种技术话。响应体特征现在只用于
///   日志标注变体（见 [forumWafVariant]），不参与判定。
/// - 200 形态：**状态码 200 也可能是挑战页**。此前被当普通 200 喂给解析器，
///   解析出来全是垃圾 → 整个论坛「打不开」。这一形态没有状态码可用，仍按响应体
///   特征识别。
bool isForumWafChallenge(int status, String body) {
  if (body.contains('acw_sc__v2') && body.contains('arg1=')) return true;
  return status == 405;
}

/// 云端限流标记（y300 的口径）：`x-tengine-error: denied by http_auto_ratelimit`。
///
/// 本站是否真的会下发未实测，只做识别与日志标注，**不参与判定、不改变重放策略**。
/// 其余 `x-tengine-error` 值按「明确拒绝」看，同样只进日志。
const String kTengineRateLimit = 'denied by http_auto_ratelimit';

/// 挑战层的票据按前缀分两类。哪一类能过，取决于挑战是谁发的，不能互换。
///
/// 这里只认前缀，不复述票据全名：名字来自 `ForumSession` 那份并入名单，改一处就够。
/// `acw` 前缀对 200 形态，`nox` 前缀对 405 家族。
const String kAcwTicketPrefix = 'acw';
const String kNoxTicketPrefix = 'nox';

/// 挑战变体标注（用于日志与挑票，四个取值：`nox` / `acw` / `tengine` / `none`）。
///
/// 判定顺序：限流标记 → 非 405 只可能是 acw（这类挑战不走 200）→ 405 看响应体标记。
/// 标记按**小写**比对：实测挑战页写的是 `__noxExpire`（大写 E），脚本地址是
/// `…/2.1/nox_20260413.js`（`nox_` 前面没有斜杠），照原样写成小写 + 带斜杠会漏。
String forumWafVariant(int status, String body, Map<String, String> headers) {
  final tengine = _headerOf(headers, 'x-tengine-error')?.trim().toLowerCase();
  if (tengine == kTengineRateLimit) return 'tengine';
  if (status != 405) return 'acw';
  final lower = body.toLowerCase();
  final marked = lower.contains('__noxexpire') ||
      lower.contains('nox_') ||
      lower.contains('gangplank_');
  return marked ? 'nox' : 'none';
}

/// 这次挑战该拿哪一类票去重放；null = 不重放。
///
/// - `acw`：200 形态，认 acw 前缀的票；
/// - `nox` / `none`：405 家族，只认 nox 前缀的票（`none` 只是没认出标记，仍是这族）；
/// - `tengine`：云端限流，重放一次不会变好，直接不重放。
///
/// 2026-12-02 真机取证：405 挑战时 WebView 里只有 acw 那张票，拿去重放必然还是 405。
/// 按形态挑票之后，这种情况不再白发一个请求，日志也能直接看出「缺哪张票」。
String? wafTicketPrefixFor(String variant) {
  if (variant == 'acw') return kAcwTicketPrefix;
  if (variant == 'nox' || variant == 'none') return kNoxTicketPrefix;
  return null;
}

String? _headerOf(Map<String, String> headers, String name) {
  final direct = headers[name];
  if (direct != null) return direct;
  for (final e in headers.entries) {
    if (e.key.toLowerCase() == name) return e.value;
  }
  return null;
}

/// 罐里是否已经有某一类票（按名字前缀找，不复述票据全名）。
bool _jarHasTicketPrefix(String prefix) {
  final cookie = ForumSession.cookieHeader();
  if (cookie == null || cookie.isEmpty) return false;
  for (final part in cookie.split(';')) {
    final eq = part.indexOf('=');
    final name = (eq > 0 ? part.substring(0, eq) : part).trim();
    if (name.startsWith(prefix)) return true;
  }
  return false;
}

/// 论坛通道。单车道：间隔 400ms、并发 1，先到先走（论坛暂时没有预取场景）。
class ForumHttp {
  ForumHttp._();

  static final ForumHttp instance = ForumHttp._();

  /// 测试用：拦截所有请求、不联网。设为 null 走真实网络。
  static Future<ForumRawResponse> Function(String url)? debugHandler;

  /// 测试用：替换**真实网络发送**，结果照常经过挑战 / 借证 / 取证分支。
  ///
  /// [debugHandler] 是把整条请求短路成一条返回值，测不到恢复逻辑；要测「405 → 借证 →
  /// 重放」就得从这一层换掉，见 `test/forum_waf_test.dart`。
  static Future<ForumStubResponse> Function(
    String url,
    Map<String, String> headers,
  )? debugTransport;

  /// 测试用：替换「从 WebView 借挑战层凭据」（平台通道在测试环境不存在）。
  /// 返回实际拿到的凭据名；空列表 = 借不到。
  static Future<List<String>> Function()? debugBorrowWafPass;

  /// 每次请求真正发出前回调（比 [debugHandler] 早）。断言 UA / Referer / Cookie 用。
  static void Function(YmDebugRequest req)? debugOnSend;

  /// 最近一次请求的面包屑（诊断导出用：网络层失败没有响应原文可抓，
  /// 至少要知道卡在哪个请求上）。只记 method + path，不带任何凭据。
  static String lastRequest = '';

  /// 网络日志（环形，最近 60 条）：时间 / 方法+路径 / 结果 / 耗时。
  /// WAF 对指纹的拦截是间歇性的，散装面包屑看不出规律，完整时序才能——
  /// 诊断导出用。只记元数据，不记页面内容与 Cookie。
  static final List<String> _netLog = <String>[];

  static void _netLogAdd(String entry) {
    _netLog.add(entry);
    if (_netLog.length > 60) _netLog.removeRange(0, _netLog.length - 60);
  }

  static String netLogDump() => _netLog.isEmpty ? '(本次启动还没有请求)' : _netLog.join('\n');

  static String _last302Key = '';
  static int _last302At = 0;

  /// 302 的落点记录：只记「哪个地址跳去哪」，不带 body、不带凭据。
  /// 同一地址跳同一处时 30 秒内只留一条，别让连带跳转把环形日志刷满。
  static void _netLogAdd302(String method, String path, String? location) {
    final key = '$path|${location ?? ''}';
    final now = DateTime.now().millisecondsSinceEpoch;
    if (key == _last302Key && now - _last302At < 30000) return;
    _last302Key = key;
    _last302At = now;
    final to = (location == null || location.isEmpty) ? '(无 Location)' : location;
    _netLogAdd('${_at()} 302 $method $path → $to');
  }

  /// 仅测试用：清掉环形日志、去重窗口与借证单飞态。
  @visibleForTesting
  static void resetDiagForTest() {
    _netLog.clear();
    _lastDetailKey = '';
    _lastDetailAt = 0;
    _last302Key = '';
    _last302At = 0;
    _imgFailAt.clear();
    _wafBorrow = null;
  }

  /* ------------------------- 被拦取证（2026-12-01 临时） ------------------------- */

  /// 拦截页只在**被标记的那条路上**出现：真机同 IP 同 UA 的 WebView 一切正常，
  /// 所以拿不到挑战页原文。这里在非 2xx 时把「谁在拦」的证据直接写进环形日志：
  /// 状态 + 关键响应头 + body 前 700 字节（压成一行）+ 两侧 Cookie **名**对照。
  ///
  /// 只记名字不记值：值里可能有登录凭据。跑完定性就整体撤掉，别留在正式版里。
  static const int _kBodyHeadLimit = 700;

  static String _lastDetailKey = '';
  static int _lastDetailAt = 0;

  /// `a=1; b=2` → `a,b`（只要名字）。
  static List<String> _cookieNamesOf(String? header) {
    if (header == null || header.trim().isEmpty) return const <String>[];
    final names = <String>[];
    for (final part in header.split(';')) {
      final eq = part.indexOf('=');
      final name = (eq > 0 ? part.substring(0, eq) : part).trim();
      if (name.isNotEmpty && !names.contains(name)) names.add(name);
    }
    return names;
  }

  static String _oneLineBody(String body) {
    final head =
        body.length > _kBodyHeadLimit ? body.substring(0, _kBodyHeadLimit) : body;
    return head.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// 同一条拦截反复命中时只留一份：原文不变的话，重复记只会把别的日志挤掉。
  /// 一次挑战的多条 `取证`（变体 / 借证 / 重放）共用这一个 30 秒窗口。
  static bool _claimDetailSlot(_IsoResponse res) {
    final heads = res.headers.entries.map((e) => '${e.key}=${e.value}').join(' ');
    final key = '${res.status}|$heads|${_oneLineBody(res.body)}';
    final now = DateTime.now().millisecondsSinceEpoch;
    if (key == _lastDetailKey && now - _lastDetailAt < 30000) return false;
    _lastDetailKey = key;
    _lastDetailAt = now;
    return true;
  }

  static String _at() => DateTime.now().toString().substring(11, 19);

  /// 写「谁在拦」的证据。[claim] 为 null 时自己判定 30 秒窗口（非挑战的 4xx / 5xx
  /// 走这条）；挑战路径已在借证前认领过窗口，传 true 直接记、传 false 直接跳过。
  static Future<void> _logFailureDetail(
    String method,
    String path,
    _IsoResponse res, {
    bool? claim,
  }) async {
    if (claim == false) return;
    if (claim == null && !_claimDetailSlot(res)) return;
    try {
      final oneLine = _oneLineBody(res.body);
      final heads = res.headers.entries.map((e) => '${e.key}=${e.value}').join(' ');
      final setCookieNames = <String>[];
      for (final line in res.setCookie) {
        final first = line.split(';').first;
        final eq = first.indexOf('=');
        if (eq > 0) setCookieNames.add(first.substring(0, eq).trim());
      }

      final at = _at();
      _netLogAdd('$at 取证 $method $path → ${res.status} $heads'
          '${setCookieNames.isEmpty ? '' : ' set-cookie名字=${setCookieNames.join("+")}'}');
      _netLogAdd('$at 取证 body $oneLine');
      _netLogAdd('$at 取证 cookie原生=[${_cookieNamesOf(ForumSession.cookieHeader()).join(",")}]');

      var webview = '(读不到)';
      try {
        final raw = await YmNative.cookie('$kForumBase/')
            .timeout(const Duration(seconds: 3));
        webview = raw.trim().isEmpty ? '(空)' : _cookieNamesOf(raw).join(',');
      } catch (_) {
        // 通道不可用 / 超时：如实留「读不到」，不阻塞请求
      }
      _netLogAdd('$at 取证 cookieWebView=[$webview]');
    } catch (_) {
      // 取证本身失败绝不能影响请求结果
    }
  }

  /* -------------------------- 借证（挑战层凭据） -------------------------- */

  /// 借证上限：WebView 取 Cookie 是异步平台通道，测试环境可能永不返回。
  /// 这个通道被所有论坛请求共用，等太久等于整站卡住。
  static const Duration kWafBorrowTimeout = Duration(seconds: 3);

  static Future<List<String>>? _wafBorrow;

  /// 从 WebView 借一次挑战层凭据，**单飞**：并发请求同时被拦时共用同一次借证
  /// （平台通道慢，各借各的会互相踩）。借完无论成败立刻放开，下一次挑战重新试。
  ///
  /// 返回实际拿到的凭据名（空列表 = 借不到或通道超时）。
  @visibleForTesting
  static Future<List<String>> borrowWafPassOnce() {
    final running = _wafBorrow;
    if (running != null) return running;
    final task = _runWafBorrow().timeout(
      kWafBorrowTimeout,
      onTimeout: () => const <String>[],
    );
    _wafBorrow = task;
    unawaited(task.whenComplete(() {
      if (identical(_wafBorrow, task)) _wafBorrow = null;
    }));
    return task;
  }

  static Future<List<String>> _runWafBorrow() async {
    final hook = debugBorrowWafPass;
    if (hook != null) {
      try {
        return await hook();
      } catch (_) {
        return const <String>[];
      }
    }
    final hits = <String>[];
    final got = await ForumSession.absorbWafPassFromWebview(into: hits);
    return got ? hits : const <String>[];
  }

  /// 图片加载失败诊断（2026-11-15 加）：头像/帖子图走 Flutter 自带的
  /// Image.network，**不经过本通道**——失败时既没 URL 也没状态码，排查全靠猜
  ///（用户实机反复复现「网页能加载、App 不能」的图片问题）。调用方把
  /// URL + 失败详情传进来，进同一个环形日志，关于页一复制就有。
  /// 只记元数据；同一失败（URL+详情）**10 秒窗口内只记一条**——errorBuilder
  /// 会随界面重建反复触发，真机实证（0.1.22）：验证窗口期一条头像兜圈能刷出
  /// 十几条同款，把别的日志全淹了。0.1.22 前只挡「连续重复」，URL 一交替
  /// 就挡不住（0.1.22 修）。
  static final Map<String, int> _imgFailAt = <String, int>{};

  static void logImageFailure(String url, String detail) {
    final where = url.length > 120 ? url.substring(0, 120) : url;
    final entry = '${DateTime.now().toString().substring(11, 19)} IMG ✗ $detail $where';
    final key = '$detail $where';
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = _imgFailAt[key];
    if (last != null && now - last < 10000) return;
    _imgFailAt[key] = now;
    // 粗修剪：键太多时挤掉最旧的（窗口判定按值比，删键不影响正确性）
    if (_imgFailAt.length > 8) {
      var oldest = '';
      var oldestAt = now;
      _imgFailAt.forEach((k, v) {
        if (v <= oldestAt) {
          oldestAt = v;
          oldest = k;
        }
      });
      _imgFailAt.remove(oldest);
    }
    _netLogAdd(entry);
  }

  int _running = 0;
  int _lastAt = 0;

  static const _gap = Duration(milliseconds: 400);

  Future<ForumRawResponse> request(
    String path, {
    String method = 'GET',
    String? body,
    String? contentType,
    bool redirectOk = false,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 20),
    String? referer,
  }) {
    // 测试 stub 直接走、不进车道：stub 不联网，节流没有意义，
    // 而车道的等待定时器在 widget 测试的假时钟下会让 pumpAndSettle 提前收工、请求挂死。
    if (debugHandler != null) {
      return _send(
        method: method,
        path: path,
        body: body,
        contentType: contentType,
        redirectOk: redirectOk,
        headers: headers ?? const <String, String>{},
        timeout: timeout,
        referer: referer,
      );
    }
    return _enqueue(
      method: method,
      path: path,
      body: body,
      contentType: contentType,
      redirectOk: redirectOk,
      headers: headers ?? const <String, String>{},
      timeout: timeout,
      referer: referer,
    );
  }

  /// 表单 POST（`application/x-www-form-urlencoded`）。搜索（POST+302）与
  /// 阶段 2 的收藏 / 签到走它：优先级最高、不重试、允许 302。
  Future<ForumRawResponse> requestForm(
    String path,
    Map<String, String> fields, {
    Duration timeout = const Duration(seconds: 20),
    Map<String, String>? headers,
    String? referer,
  }) {
    final encoded = fields.entries
        .map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
        .join('&');
    return request(
      path,
      method: 'POST',
      body: encoded,
      contentType: 'application/x-www-form-urlencoded',
      redirectOk: true,
      headers: headers,
      timeout: timeout,
      referer: referer,
    );
  }

  Future<ForumRawResponse> _enqueue({
    required String method,
    required String path,
    required String? body,
    required String? contentType,
    required bool redirectOk,
    required Map<String, String> headers,
    required Duration timeout,
    required String? referer,
  }) async {
    // 串行车道：等前一个走完，再保证与上一个**开始时间**至少隔 400ms。
    while (_running > 0) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final startAt = _lastAt + _gap.inMilliseconds > now ? _lastAt + _gap.inMilliseconds : now;
    _lastAt = startAt;
    _running += 1;
    try {
      // 等待量钳到 400ms 上限：墙钟只会前进，正常最多等一个 gap；
      // 但测试的假时钟每个用例归零、设备休眠后恢复也会跳变，
      // 不钳的话会算出几秒的病态等待，请求永远挂起。
      final wait = (startAt - now).clamp(0, _gap.inMilliseconds);
      if (wait > 0) await Future<void>.delayed(Duration(milliseconds: wait));
      return await _sendWithRetry(
        method: method,
        path: path,
        body: body,
        contentType: contentType,
        redirectOk: redirectOk,
        headers: headers,
        timeout: timeout,
        referer: referer,
      );
    } finally {
      _running -= 1;
    }
  }

  /// 失败重试（写表单 POST 不重试：写操作重放有风险；GET 共 3 次尝试，
  /// 退避 1.4s / 3s——2026-11-14 真机实证：WAF 对 Dart 指纹有**间歇性**连接重置，
  /// 单次重试不够穿过，多试两次基本能过；登录要求 / WAF 挑战页不重试）。
  Future<ForumRawResponse> _sendWithRetry({
    required String method,
    required String path,
    required String? body,
    required String? contentType,
    required bool redirectOk,
    required Map<String, String> headers,
    required Duration timeout,
    required String? referer,
  }) async {
    Object? lastErr;
    final attempts = (method == 'POST') ? 1 : 3;
    const backoffs = [Duration(milliseconds: 1400), Duration(seconds: 3)];
    for (var attempt = 0; attempt < attempts; attempt++) {
      try {
        return await _send(
          method: method,
          path: path,
          body: body,
          contentType: contentType,
          redirectOk: redirectOk,
          headers: headers,
          timeout: timeout,
          referer: referer,
        );
      } catch (e) {
        // 登录要求 / WAF 不是网络抖动，不重试
        if (e is YmHttpError && (e.isLoginRequired || e.code == 'WAF')) rethrow;
        lastErr = e;
        if (attempt < backoffs.length) {
          await Future<void>.delayed(backoffs[attempt]);
        }
      }
    }
    throw lastErr ?? YmHttpError('网络请求失败', code: 'NETWORK');
  }

  Future<ForumRawResponse> _send({
    required String method,
    required String path,
    required String? body,
    required String? contentType,
    required bool redirectOk,
    required Map<String, String> headers,
    required Duration timeout,
    required String? referer,
  }) async {
    final finalHeaders = <String, String>{
      HttpHeaders.acceptHeader: 'text/html,*/*;q=0.9',
      HttpHeaders.userAgentHeader: kForumMobileUa,
      HttpHeaders.acceptEncodingHeader: 'identity',
      HttpHeaders.acceptLanguageHeader: 'zh-CN,zh;q=0.9',
      // 论坛附件的硬口径：Referer 指到 bbs 本站，不带就 403
      HttpHeaders.refererHeader: referer ?? '$kForumBase/',
    };
    final cookie = ForumSession.cookieHeader();
    if (cookie != null && cookie.isNotEmpty) {
      finalHeaders[HttpHeaders.cookieHeader] = cookie;
    }
    List<int>? bodyBytes;
    if (body != null && contentType != null) {
      finalHeaders[HttpHeaders.contentTypeHeader] = contentType;
      bodyBytes = utf8.encode(body);
    }
    // 额外头放最后：写操作要靠它覆盖任意一项（含 Cookie / Referer）
    if (headers.isNotEmpty) finalHeaders.addAll(headers);

    debugOnSend?.call(YmDebugRequest(
      path: path,
      method: method,
      headers: Map<String, String>.unmodifiable(finalHeaders),
      body: body,
    ));

    lastRequest = '$method $path';

    final stub = debugHandler;
    if (stub != null) return await stub(kForumBase + path);

    Future<_IsoResponse> sendIso() async {
      final sw = Stopwatch()..start();
      final at = DateTime.now().toString().substring(11, 19);
      final stubTransport = debugTransport;
      if (stubTransport != null) {
        final r = await stubTransport(kForumBase + path, finalHeaders);
        _netLogAdd('$at $method $path → ${r.status} (stub)');
        return _IsoResponse(
          status: r.status,
          body: r.body,
          setCookie: r.setCookie,
          headers: r.headers,
          location: r.location,
        );
      }
      try {
        final r = await Isolate.run<_IsoResponse>(() => _isoSend(_IsoRequest(
              method: method,
              url: kForumBase + path,
              timeout: timeout,
              headers: finalHeaders,
              body: bodyBytes,
            )));
        _netLogAdd('$at $method $path → ${r.status} (${sw.elapsedMilliseconds}ms)');
        return r;
      } on TimeoutException {
        _netLogAdd('$at $method $path ✗ 超时 (${sw.elapsedMilliseconds}ms)');
        throw YmHttpError('网络请求超时', code: 'NETWORK');
      } on SocketException {
        _netLogAdd('$at $method $path ✗ 连接失败 (${sw.elapsedMilliseconds}ms)');
        throw YmHttpError('网络连接失败', code: 'NETWORK');
      } on HandshakeException {
        _netLogAdd('$at $method $path ✗ TLS握手被拒 (${sw.elapsedMilliseconds}ms)');
        throw YmHttpError('安全连接失败', code: 'NETWORK');
      }
    }

    var res = await sendIso();

    // 挑战响应：按形态挑一张对口的票重放一次（详见 [wafTicketFor]）。只重放一次，
    // 仍被拦就是真的过不去 → 人话报错，别无限撞。
    final challenged = isForumWafChallenge(res.status, res.body);
    final variant =
        challenged ? forumWafVariant(res.status, res.body, res.headers) : 'none';
    final wanted = challenged ? wafTicketPrefixFor(variant) : null;
    // 一次挑战的多条取证共用同一个 30 秒窗口：原文不变时重复记会把别的日志挤掉。
    final claim = challenged && _claimDetailSlot(res);
    if (challenged) {
      if (claim) {
        _netLogAdd('${_at()} 取证 挑战变体 body标记=[$variant]');
      }
      if (wanted == null) {
        // 云端限流：重放没有意义，连借证都不做。
        if (claim) _netLogAdd('${_at()} 取证 重放 跳过 形态=[$variant]');
      } else {
        // 罐里已经有这类票就不用去 WebView 借：省一次平台通道往返。
        final inJar = _jarHasTicketPrefix(wanted);
        final hits = inJar ? const <String>[] : await borrowWafPassOnce();
        if (claim) {
          _netLogAdd('${_at()} 取证 借证 命中=[${hits.join(",")}] 需要=[$wanted]'
              '${inJar ? "（罐里已有）" : ""}');
        }
        final ready = inJar || hits.any((h) => h.startsWith(wanted));
        if (ready) {
          // 票要进这一次重放的请求头；调用方显式指定了 Cookie（写操作）时不覆盖。
          if (!headers.containsKey(HttpHeaders.cookieHeader)) {
            final cookie = ForumSession.cookieHeader();
            if (cookie != null && cookie.isNotEmpty) {
              finalHeaders[HttpHeaders.cookieHeader] = cookie;
            }
          }
          res = await sendIso();
          if (claim) _netLogAdd('${_at()} 取证 重放 → ${res.status}');
        } else if (claim) {
          // 票种不对口：不拿别的票撞，白跑一次请求而已。
          _netLogAdd('${_at()} 取证 重放 跳过 缺=[$wanted]');
        }
      }
    }

    ForumSession.absorbSetCookie(res.setCookie);

    // 取证（2026-12-01 临时）：挑战页 / 4xx / 5xx 的原文只在这里能拿到。
    final waf = isForumWafChallenge(res.status, res.body);
    if (waf || res.status < 200 || res.status >= 400) {
      await _logFailureDetail(method, path, res, claim: challenged ? claim : null);
    }
    if (waf) {
      throw YmHttpError('论坛正在安全验证，约 30 秒后再试', code: 'WAF', status: res.status);
    }
    if (res.status >= 200 && res.status < 300) {
      return ForumRawResponse(status: res.status, body: res.body);
    }
    if (res.status >= 300 && res.status < 400) {
      // Discuz 用 302 表示「去登录」（文学区等游客不可读）；
      // 搜索 POST 也用 302 表示「去看结果页」，由 redirectOk 区分。
      if (redirectOk) {
        return ForumRawResponse(status: res.status, body: res.body, location: res.location);
      }
      // 302 多半是站点波动（会话瞬时失效、临时跳转），客户端分不出真假，
      // 所以判定与重试都不改，只留一条落点记录：跳去哪决定了下次怎么处理。
      _netLogAdd302(method, path, res.location);
      throw YmHttpError('需要登录后才能使用', code: 'LOGIN_REQUIRED', status: res.status);
    }
    throw YmHttpError('站点返回 ${res.status}', code: 'HTTP', status: res.status);
  }
}
