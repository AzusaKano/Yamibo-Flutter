import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show decodeImageFromList;

import '../cache/ym_cache_store.dart';
import 'forum_api.dart';
import 'forum_collection.dart';
import 'forum_models.dart';
import 'forum_parser.dart';

/// 合集封面：取合集第一条帖子的首图，缩到 2× 显示尺寸后**长期落盘**。
///
/// 口径：
/// - 落 `covers/collection-<id>.png`（与作品封面同目录、同原子写）；
/// - 只存缩图，不存原图（漫画页常 1~3MB，只显示 46×62）；
/// - 取不到图就什么都不写，界面回落到首字块；
/// - 记录的来源 tid 存在 meta 里，首条变了才重拉。
///
/// 触发点只有「进合集内页」：书架列表不批量拉图，否则一屏十几行就是十几个请求。
class CollectionCoverState {
  const CollectionCoverState({required this.sourceTid, this.updated = false});

  final String sourceTid;
  final bool updated;
}

/// 缩略图宽度 = 显示宽 46 的 2 倍。
const int kCollectionCoverWidth = 92;

/// 首图的取值：先看首楼，首楼没图再按楼层往后找。
///
/// 只用正文里的真图（[ForumPost.images]），不碰头像与表情。
String ymFirstImageUrl(List<ForumPost> posts) {
  if (posts.isEmpty) return '';
  final ordered = <ForumPost>[...posts]
    ..sort((a, b) => a.floor.compareTo(b.floor));
  for (final post in ordered) {
    for (final url in post.images) {
      if (url.trim().isEmpty) continue;
      return url.trim();
    }
  }
  return '';
}

/// 拉一次封面并落盘。返回本次实际用的来源 tid（没拉也返回判断结果）。
///
/// [force] = 忽略「本地已有且来源没变」，强制重拉（给将来的「重新抓封面」留口）。
Future<CollectionCoverState> refreshCollectionCover(
  String collectionId, {
  bool force = false,
}) async {
  final collection = ForumCollectionStore.instance.byId(collectionId);
  if (collection == null) return const CollectionCoverState(sourceTid: '');
  final entries = collection.flatEntries;
  if (entries.isEmpty) return const CollectionCoverState(sourceTid: '');
  final tid = entries.first.tid;

  final cache = YmCache.instance;
  final hasFile = cache.peekCollectionCover(collectionId) != null;
  final meta = await cache.readMeta('collection', collectionId);
  final recordedTid = meta?['coverTid'] ?? '';

  if (!force && hasFile && recordedTid == tid) {
    return CollectionCoverState(sourceTid: tid);
  }

  try {
    final html = await fetchForumThreadHtml(tid);
    final page = parseThreadPage(html, tid: tid, page: 1);
    final url = ymFirstImageUrl(page.posts);
    if (url.isEmpty) {
      // 首楼没图：保留现状（有旧图就继续用，没有就显示首字块）。
      return CollectionCoverState(sourceTid: tid);
    }
    final raw = await fetchForumImageBytes(url);
    final shrunk = await ymShrinkCover(raw);
    if (shrunk == null) return CollectionCoverState(sourceTid: tid);
    await cache.writeCollectionCover(collectionId, shrunk);
    await cache.writeMeta('collection', collectionId, <String, String>{
      'coverTid': tid,
    });
    return CollectionCoverState(sourceTid: tid, updated: true);
  } catch (_) {
    // 网络 / 解析任何一步失败都不改现状，封面是附属件。
    return CollectionCoverState(sourceTid: tid);
  }
}

/// 把图片字节缩到 [kCollectionCoverWidth] 宽并编码成 PNG。
///
/// Flutter 只能编码 PNG，所以扩展名是 .png。缩过之后一张约 20~40KB。
/// 解码失败返回 null（调用方保留首字块）。
Future<Uint8List?> ymShrinkCover(List<int> bytes, {int width = 0}) async {
  final target = width > 0 ? width : kCollectionCoverWidth;
  try {
    final codec = await ui.instantiateImageCodec(
      Uint8List.fromList(bytes),
      targetWidth: target,
      allowUpscaling: false,
    );
    final frame = await codec.getNextFrame();
    final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    frame.image.dispose();
    codec.dispose();
    if (data == null) return null;
    return data.buffer.asUint8List();
  } catch (_) {
    return null;
  }
}

/// 仅供测试：确认缩图链路在测试环境也能跑（返回解码后的宽高）。
Future<(int, int)?> ymCoverSizeOf(List<int> bytes) async {
  try {
    final image = await decodeImageFromList(Uint8List.fromList(bytes));
    final size = (image.width, image.height);
    image.dispose();
    return size;
  } catch (_) {
    return null;
  }
}
