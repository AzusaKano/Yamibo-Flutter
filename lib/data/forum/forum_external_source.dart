/// 站外更新源：把一个普通 http(s) 链接抓成原文。
///
/// 为什么单独一个文件：更新源有两种形态——论坛帖子（tid，走论坛登录态与
/// 单车道节流）与站外页面（绝对 URL，无登录态）。抓取路径不同，但**提取与
/// 解析完全共用**（`extractCollectionJson` / `YamiboCollectionCodec`），因为
/// 提取器只认首楼正文与 JSON 文本，不认域名。
///
/// 能力边界：
/// - 只认 http / https，其他协议（file、content、intent…）一律拒绝；
/// - 不带 cookie、不带 referer、不共享论坛的会话与节流；
/// - 有超时与体积上限，避免把一个大文件整个读进内存；
/// - 不做「像不像论坛」的判断：拿到什么交给提取器，认不出就报错。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../http.dart' show YmHttpError;

/// 一次性抓取的体积上限。分享用的一份合集 JSON 只有几十 KB，
/// 4 MB 足够宽容，又不至于把几百 MB 的页面拖死。
const int kExternalSourceMaxBytes = 4 * 1024 * 1024;

/// 抓取超时。站外站点可能很慢，但不该无限等。
const Duration kExternalSourceTimeout = Duration(seconds: 15);

final RegExp _httpScheme = RegExp(r'^https?://', caseSensitive: false);

/// 测试钩子：非空时接管全部站外抓取，返回原文（与 `YmHttp.debugHandler`、
/// `ForumHttp.debugHandler` 同一约定）。生产代码永远不设置它。
Future<String> Function(String url)? debugExternalSourceHandler;

/// 这串更新源是不是站外绝对链接（而不是论坛 tid）。
bool isExternalSourceUrl(String raw) => _httpScheme.hasMatch(raw.trim());

/// 把绝对链接抓成正文。
///
/// 失败一律抛 [YmHttpError]：调用方按 `code` 映射提示，与论坛侧同一套
/// （`NETWORK` / `HTTP`）。解码按 UTF-8（宽松）——分享用的页面是我们自己
/// 让用户挂的静态文件，不追求兼容 GBK 老站。
Future<String> fetchExternalSourceHtml(
  String url, {
  Duration timeout = kExternalSourceTimeout,
  int maxBytes = kExternalSourceMaxBytes,
}) async {
  final target = url.trim();
  final hook = debugExternalSourceHandler;
  if (hook != null) return hook(target);

  final uri = Uri.tryParse(target);
  if (uri == null ||
      !(uri.scheme == 'http' || uri.scheme == 'https') ||
      uri.host.isEmpty) {
    throw YmHttpError('这个链接打不开', code: 'NETWORK');
  }

  final client = HttpClient()
    ..connectionTimeout = timeout
    ..userAgent = 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';

  try {
    final request = await client.getUrl(uri).timeout(timeout);
    request.followRedirects = true;
    request.maxRedirects = 5;
    final response = await request.close().timeout(timeout);

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw YmHttpError(
        '这个链接打不开（${response.statusCode}）',
        code: 'HTTP',
        status: response.statusCode,
      );
    }

    final bytes = <int>[];
    await for (final chunk in response.timeout(timeout)) {
      bytes.addAll(chunk);
      if (bytes.length > maxBytes) {
        throw YmHttpError('这个页面太大了，读不进来', code: 'HTTP');
      }
    }
    return const Utf8Decoder(allowMalformed: true).convert(bytes);
  } on YmHttpError {
    rethrow;
  } on TimeoutException {
    throw YmHttpError('网络没能连上，稍后再试', code: 'NETWORK');
  } on SocketException {
    throw YmHttpError('网络没能连上，稍后再试', code: 'NETWORK');
  } on HttpException {
    throw YmHttpError('这个链接打不开', code: 'NETWORK');
  } finally {
    client.close(force: true);
  }
}
