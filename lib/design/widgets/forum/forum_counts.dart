import 'package:flutter/material.dart';

import '../../theme.dart';
import '../../tokens.dart';
import '../glyph.dart';

/// 主题行右端的「浏览 / 回复」计数：**图标 + 数字**。
///
/// 合并背景（2026-12-05）：帖子列表行（`YmForumThreadRow`）与搜索结果行
/// （`forum_search_page` 的 `_ResultRow`）本来就是同一外观，却各写了一份
/// 「`1.2万 阅 · 56 回`」。换图标时顺手收成这一件，两处共用。
///
/// 为什么换：文字档是两个 12px 汉字（`阅` / `回`，各 12px）+ 一个中点分隔（≈10.6px）
/// ≈ 35px；图标档是两枚 15 盒字形（eye 墨迹 10.6、reply 8.5）+ 两处 3px + 一组 8px
/// ≈ 29px。同一行**净省 5~6px**，这截宽度直接还给左边的作者 / 时间
/// （12-02 实测「作者名一长，时间就被压掉半截」的那一格）。
///
/// 字形出处：资产包 T18-35 `eye` / T18-38 `reply`，逐值照抄。
class YmForumCounts extends StatelessWidget {
  const YmForumCounts({super.key, this.views, this.replies});

  /// 已格式化好的浏览数（含「万」缩写）。null 或空串 = 站点没给，不印。
  final String? views;

  /// 回复数，口径同上。
  final String? replies;

  /// 行内盒。**15 是当前取档**（2026-12-05 用户按真机观感从 14 上调，让眼与回旋
  /// 更清楚）；上限仍在 15~16 —— 再大（20 盒正文裸档）眼高会到 11px，比 12px 汉字
  /// 还显眼，换图标省宽的意义就没了。
  static const double iconBox = 15;

  /// 图标与数字的间距（字距级别，不要再大）。
  static const double iconGap = 3;

  /// 两组之间的间距（比字内间距大一档，读得开）。
  static const double pairGap = 8;

  static String? _clean(String? s) => (s == null || s.isEmpty) ? null : s;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    final v = _clean(views);
    final r = _clean(replies);
    if (v == null && r == null) return const SizedBox.shrink();

    final style = TextStyle(fontSize: YmFont.small12, color: c.text3);

    Widget group(YmGlyphKind kind, String label, String text) => Semantics(
      label: '$label $text',
      container: true,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          YmGlyph(kind: kind, size: iconBox, color: c.text3),
          const SizedBox(width: iconGap),
          Text(text, style: style),
        ],
      ),
    );

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (v != null) group(YmGlyphKind.eye, '浏览', v),
        if (v != null && r != null) const SizedBox(width: pairGap),
        if (r != null) group(YmGlyphKind.reply, '回复', r),
      ],
    );
  }
}
