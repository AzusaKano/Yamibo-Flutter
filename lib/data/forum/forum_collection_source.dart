/// 合集更新源：从分享帖第 1 页里认出合集 JSON。
///
/// **按内容识别，不依赖 `[code]` 容器**：分享者用不用代码块都能读。
/// 只做两件事——提取文本、给文本算指纹；解析与落库仍走
/// [YamiboCollectionCodec]，这里不认识合集结构。
library;

import 'dart:convert';

import 'forum_collection.dart';

/// 从帖子 HTML 提取并解码分享的合集。认不出 / 解不开返回 null。
///
/// 提取与解码两步都失败成 null：调用方只需要知道「这帖能不能导入」。
Collection? collectionFromThreadHtml(String threadHtml) {
  final jsonText = extractCollectionJson(threadHtml);
  if (jsonText == null) return null;
  try {
    final json = jsonDecode(jsonText);
    if (json is! Map<String, Object?>) return null;
    return const YamiboCollectionCodec().decode(json);
  } on FormatException {
    return null;
  }
}

/// 从帖子第 1 页 HTML 里提取合集 JSON 文本。认不出返回 null。
///
/// 步骤：取页面第一个首楼正文 → 去掉引用块与编辑标记 → 剥标签、还原实体 →
/// 定位 `{"schema"…"yamibo.collection/` → 字符串感知的平衡括号扫描。
/// 标题里出现花括号 / 引号 / 反斜杠都不影响扫描。
String? extractCollectionJson(String threadHtml) {
  final inner = _firstMessageInner(threadHtml);
  if (inner == null) return null;

  var text = _stripDivByClass(inner, 'quote');
  text = text.replaceAll(_pStatus, '');
  text = _flatten(text);
  text = _decodeEntities(text);

  final marker = _schemaMarker.firstMatch(text);
  if (marker == null) return null;
  return _balancedObject(text, marker.start);
}

/// 指纹 = 提取出的 JSON 文本的稳定哈希（不是整页 HTML）。
///
/// 用 FNV-1a 64 十六进制串，只用于相等比较，不进界面。
String sourceJsonFingerprint(String jsonText) {
  var hash = 0xcbf29ce484222325;
  for (final byte in utf8.encode(jsonText)) {
    hash ^= byte;
    hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  return hash.toRadixString(16).padLeft(16, '0');
}

/* ------------------------------ 提取 ------------------------------ */

final RegExp _divOpen =
    RegExp(r'<div\b[^>]*>', caseSensitive: false);
final RegExp _classAttr =
    RegExp(r'''class\s*=\s*["']([^"']*)["']''', caseSensitive: false);
final RegExp _divToken =
    RegExp(r'<div\b|</div\s*>', caseSensitive: false);
final RegExp _pStatus =
    RegExp(r'<i\b[^>]*pstatus[^>]*>[\s\S]*?</i\s*>', caseSensitive: false);
final RegExp _schemaMarker =
    RegExp(r'\{\s*"schema"\s*:\s*"yamibo\.collection/');

/// 首楼正文：页面第一个带 `message` 类的 div 的内部 HTML。
String? _firstMessageInner(String html) {
  for (final open in _divOpen.allMatches(html)) {
    final classes = _classAttr.firstMatch(open.group(0)!)?.group(1);
    if (!_hasClass(classes, 'message')) continue;
    final close = _divCloseStart(html, open.end);
    if (close < 0) return null;
    return html.substring(open.end, close);
  }
  return null;
}

bool _hasClass(String? raw, String token) {
  if (raw == null) return false;
  for (final name in raw.split(RegExp(r'\s+'))) {
    if (name == token) return true;
  }
  return false;
}

/// 从 [start]（已在某个 div 内部）向后找配对的 `</div>`，返回其起始下标。
/// 用 div 深度计数：正文里可能嵌套引用块等 div，非贪婪正则会在第一层就断。
int _divCloseStart(String html, int start) {
  var depth = 1;
  for (final token in _divToken.allMatches(html, start)) {
    final tag = token.group(0)!;
    if (tag.startsWith('</')) {
      depth--;
      if (depth == 0) return token.start;
    } else {
      depth++;
    }
  }
  return -1;
}

/// 删掉所有带 [token] 类的 div 整段（引用内容不参与识别，防误认）。
String _stripDivByClass(String html, String token) {
  var out = html;
  while (true) {
    int? openStart;
    var openEnd = -1;
    for (final open in _divOpen.allMatches(out)) {
      final classes = _classAttr.firstMatch(open.group(0)!)?.group(1);
      if (!_hasClass(classes, token)) continue;
      openStart = open.start;
      openEnd = open.end;
      break;
    }
    if (openStart == null) return out;
    final closeStart = _divCloseStart(out, openEnd);
    final closeEnd = closeStart < 0 ? -1 : out.indexOf('>', closeStart);
    if (closeEnd < 0) return out.substring(0, openStart);
    out = out.substring(0, openStart) + out.substring(closeEnd + 1);
  }
}

/// `<br>` 变换行，其余标签剥掉。JSON 在纯文本里，没有需要保留的标签。
String _flatten(String ftext) => ftext
    .replaceAll(RegExp(r'<br\s*/?\s*>', caseSensitive: false), '\n')
    .replaceAll(RegExp(r'<[^>]*>'), '');

/// 还原 HTML 实体。数字实体先还原，`&amp;` 最后，避免二次还原。
String _decodeEntities(String text) {
  var out = text.replaceAllMapped(
    RegExp(r'&#x([0-9a-fA-F]+);'),
    (m) => _charOf(int.tryParse(m.group(1)!, radix: 16)),
  );
  out = out.replaceAllMapped(
    RegExp(r'&#(\d+);'),
    (m) => _charOf(int.tryParse(m.group(1)!)),
  );
  return out
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&');
}

String _charOf(int? code) {
  if (code == null || code < 0 || code > 0x10FFFF) return '';
  return String.fromCharCode(code);
}

/// 从 markdown 的 `{` 起做字符串感知的平衡括号扫描，截出完整对象文本。
String? _balancedObject(String text, int start) {
  var depth = 0;
  var inString = false;
  var escaped = false;
  for (var i = start; i < text.length; i++) {
    final ch = text[i];
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (ch == r'\') {
        escaped = true;
      } else if (ch == '"') {
        inString = false;
      }
      continue;
    }
    if (ch == '"') {
      inString = true;
    } else if (ch == '{') {
      depth++;
    } else if (ch == '}') {
      depth--;
      if (depth == 0) return text.substring(start, i + 1);
    }
  }
  return null;
}
