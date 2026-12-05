import 'package:flutter/material.dart';

import '../../../data/forum/forum_models.dart';
import '../../pressable.dart';
import '../../theme.dart';
import '../../tokens.dart';
import 'forum_counts.dart';
import 'forum_mark.dart';

/// 帖子行（草稿 `yf-thread`）：角标 + 标题（16/700 最多两行）+ 元信息行
/// （作者 · 时间 · #分类，右对齐「N 回 · M 阅」）。
///
/// [compact] = 板块页置顶行（草稿 B 屏置顶条）：单行 15 号、角标内联、无元信息。
/// 行的可点回调必传；置顶公告没有 tid 时页面层传 null 并自行给「去网页看」的出口。
class YmForumThreadRow extends StatelessWidget {
  const YmForumThreadRow({
    super.key,
    required this.thread,
    required this.onTap,
    this.compact = false,
    this.showAuthor = true,
  });

  final ForumThreadSummary thread;
  final VoidCallback? onTap;
  final bool compact;

  /// 元信息里是否印作者。
  ///
  /// 个人主页的「TA 的主题」里每条作者恒为同一个人（页头已经写着是谁），
  /// 印出来是零信息量的重复，还占掉时间要用的宽度——那一处传 false。
  final bool showAuthor;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;

    final mark = thread.badge.isEmpty
        ? null
        : YmForumMark(thread.badge, style: _markStyle(thread.badge));

    if (compact) {
      return YmPressable(
        kind: YmPressKind.row,
        radius: BorderRadius.zero,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              if (mark != null) ...[mark, const SizedBox(width: 6)],
              Expanded(
                child: Text(
                  thread.title,
                  style: TextStyle(
                    fontSize: YmFont.body15,
                    fontWeight: FontWeight.w700,
                    height: 1.4,
                    color: c.text,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return YmPressable(
      kind: YmPressKind.row,
      radius: BorderRadius.zero,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (mark != null) ...[mark, const SizedBox(height: 5)],
            Text(
              thread.title,
              style: TextStyle(
                fontSize: YmFont.strong16,
                fontWeight: FontWeight.w700,
                height: 1.42,
                color: c.text,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                // 元信息「站点给什么印什么」：热点推荐条目只有标题 + 日期，
                // 作者 / 计数拿不到就安静不印（不编 0；0.1.23 热区换站方
                // 热点推荐数据源时加的口径，板块列表行不受影响——字段都有）。
                //
                // 与搜索结果行同一套排法：整段一段话、统一 text3、不加粗，
                // 超长只在末尾省略。拆成几个 Flexible 时三项互相挤，作者名一长
                // 时间就被压掉半截（2026-12-02 用户实测「时间根本写不完」）。
                Expanded(
                  child: Text(
                    <String>[
                      if (showAuthor && thread.author.isNotEmpty) thread.author,
                      if (thread.time.isNotEmpty) thread.time,
                      if (thread.typeTag.isNotEmpty) '#${thread.typeTag}',
                    ].join(' · '),
                    style: TextStyle(fontSize: YmFont.small12, color: c.text3),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                // 计数换图标（2026-12-05）：两个 12px 汉字换两枚 15 盒字形，同排省
                // 5~6px，还给左边的作者 / 时间。与搜索结果行共用 [YmForumCounts]。
                if (thread.replies > 0 || thread.views > 0)
                  YmForumCounts(
                    views: thread.views > 0 ? _fmt(thread.views) : null,
                    replies: thread.replies > 0 ? _fmt(thread.replies) : null,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static ForumMarkStyle _markStyle(String badge) {
    if (badge.contains('精华')) return ForumMarkStyle.digest;
    if (badge.contains('投票')) return ForumMarkStyle.vote;
    return ForumMarkStyle.top;
  }
}

/// 计数缩写：≥1 万折成「N 万」（草稿同一口径）。
String _fmt(int n) {
  if (n >= 10000) {
    final v = (n / 10000).toStringAsFixed(1);
    return '${v.endsWith('.0') ? v.substring(0, v.length - 2) : v}万';
  }
  return '$n';
}
