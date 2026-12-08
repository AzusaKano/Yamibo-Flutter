import 'package:flutter/services.dart';

/// 原生桥（`MainActivity.kt` 的 `ym/native` 通道）。
///
/// 用途在 Kotlin 侧注释里写明：读 / 清 WebView Cookie、取私有目录、分享文本、
/// 打开浏览器、导出文件到「下载」、选文件读回。
/// 全部走 try/catch 降级：单元测试 / 桌面端没有这个通道，拿不到就当「没有」，不抛给页面。
class YmNative {
  YmNative._();

  static const MethodChannel _channel = MethodChannel('ym/native');

  /// 站点 Cookie 头（形如 `a=1; b=2`）；读不到返回空串。
  static Future<String> cookie(String url) async {
    try {
      final v = await _channel.invokeMethod<String>('getCookie', {'url': url});
      return v ?? '';
    } catch (_) {
      return '';
    }
  }

  /// 清 WebView Cookie 库；返回仍残留的 URL 数（0 = 清干净，-1 = 通道异常）。
  static Future<int> clearCookies(List<String> urls) async {
    try {
      final v = await _channel.invokeMethod<int>('clearCookies', {'urls': urls});
      return v ?? -1;
    } catch (_) {
      return -1;
    }
  }

  /// App 私有目录（`/data/user/0/<pkg>/files`）；取不到返回 null。
  static Future<String?> filesDir() async {
    try {
      return await _channel.invokeMethod<String>('filesDir');
    } catch (_) {
      return null;
    }
  }

  /// 拉起系统分享面板发一段文本（返回是否真的发出去了）。
  ///
  /// 通道不存在（测试 / 桌面端）时返回 false，由调用方降级成复制到剪贴板 ——
  /// 「分享」这个动作的底线是链接别丢，弹不弹系统面板是次要的。
  static Future<bool> shareText(String text, {String subject = ''}) async {
    if (text.isEmpty) return false;
    try {
      final v = await _channel.invokeMethod<bool>(
        'shareText',
        {'text': text, 'subject': subject},
      );
      return v ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 用系统浏览器打开一个 URL（`Intent.ACTION_VIEW`，Kotlin 侧实现）。
  ///
  /// 通道不存在（测试 / 桌面端）或拉不起来时返回 false，由调用方给人话提示。
  /// 外部浏览器没有登录态是预期结果，不在这里做 Cookie 注入。
  static Future<bool> openUrl(String url) async {
    if (url.isEmpty) return false;
    try {
      final v = await _channel.invokeMethod<bool>('openUrl', {'url': url});
      return v ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 把一段文本写成文件放进系统的「下载/Yamibo/」。
  ///
  /// Android 10+ 走 MediaStore，不需要任何权限；9 及以下要存储权限，没给时
  /// 返回 `error = 'permission'`（权限框已弹出，用户点第二次即可）。
  /// 重名不覆盖，系统会顺延成 `xxx (1).json`。
  ///
  /// [subdir] 在 Yamibo 下再分一层（整机备份走 `backups`），空串就是老行为。
  /// 两级目录在 9 及以下都会先建出来，不建会写失败。
  static Future<({bool ok, String path, String error})> exportFile({
    required String name,
    required String content,
    String mime = 'application/json',
    String subdir = '',
  }) async {
    if (name.isEmpty || content.isEmpty) {
      return (ok: false, path: '', error: 'empty');
    }
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>('exportFile', {
        'name': name,
        'content': content,
        'mime': mime,
        'subdir': subdir,
      });
      return (
        ok: raw?['ok'] == true,
        path: (raw?['path'] as String?) ?? '',
        error: (raw?['error'] as String?) ?? '',
      );
    } catch (_) {
      return (ok: false, path: '', error: 'missing');
    }
  }

  /// 拉起系统文件选择器读一个文本文件（SAF，零权限）。取消 / 读失败返回 null。
  static Future<String?> pickTextFile() async {
    try {
      return await _channel.invokeMethod<String>('pickTextFile');
    } catch (_) {
      return null;
    }
  }

  /// 同上，但把文件名与字节数一起带回来，失败也分得清是哪一种。
  ///
  /// `error` 取值：`''` 成功、`cancel` 用户取消、`tooLarge` 超过 4 MB、
  /// `read` 读不出来、`launch` 选择器起不来、`missing` 通道不存在（测试 / 桌面端）。
  /// 任何情况都不抛：调用方只按 `error` 出人话。
  static Future<({String text, String name, int bytes, String error})>
  pickTextFileEx() async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>(
        'pickTextFileEx',
      );
      if (raw == null) {
        return (text: '', name: '', bytes: 0, error: 'missing');
      }
      return (
        text: (raw['text'] as String?) ?? '',
        name: (raw['name'] as String?) ?? '',
        bytes: (raw['bytes'] as num?)?.toInt() ?? 0,
        error: (raw['error'] as String?) ?? '',
      );
    } catch (_) {
      return (text: '', name: '', bytes: 0, error: 'missing');
    }
  }

  /// 调试用：往系统 Cookie 库写一条带属性的 cookie（App 主流程不调用）。
  static Future<bool> setCookie(String url, String value) async {
    try {
      final v = await _channel
          .invokeMethod<bool>('setCookie', {'url': url, 'value': value});
      return v ?? false;
    } catch (_) {
      return false;
    }
  }
}
