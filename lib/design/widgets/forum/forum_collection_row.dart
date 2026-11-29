import 'dart:io';

import 'package:flutter/material.dart';

import '../../../data/forum/forum_collection.dart';
import '../../pressable.dart';
import '../selection.dart' show YmSelectMetrics, YmSelectionCheck;
import '../../theme.dart';
import '../../tokens.dart';
import '../glyph.dart';

/// 书架上的合集行：封面块 + 合集名（两行）+ 副行 + 右侧最近更新。
///
/// 形状对齐 [YmBookRow] / [YmForumTrackRow]：14 内距、16 标题、12 副行、11 右侧时间。
/// 副行文案（`共 N 条 · 读到 X` 等）一律取 [CollectionSummary.subtitle]，这里不拼。
@immutable
class YmCollectionRow extends StatelessWidget {
  const YmCollectionRow({
    super.key,
    required this.collection,
    required this.summary,
    this.coverFile,
    this.onTap,
    this.onLongPress,
  });

  final Collection collection;
  final CollectionSummary summary;

  /// 本机封面（进过内页拉过才有）。没有就走首字块。
  final File? coverFile;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    final name = collection.name.isEmpty ? '未命名合集' : collection.name;

    return YmPressable(
      kind: YmPressKind.row,
      radius: BorderRadius.zero,
      onTap: onTap,
      onLongPress: onLongPress,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _Cover(
              letter: name.characters.first,
              seed: collection.id.hashCode,
              file: coverFile,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: TextStyle(
                      fontSize: YmFont.strong16,
                      fontWeight: FontWeight.w700,
                      height: 1.35,
                      color: c.text,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  _SummaryLine(summary: summary),
                ],
              ),
            ),
            const SizedBox(width: 4),
            Text(
              _recentTime(collection.updatedAt),
              style: TextStyle(fontSize: YmFont.micro11, color: c.text3),
            ),
          ],
        ),
      ),
    );
  }
}

/// 副行：`共 N 条 · 读到 X`，部分失效时尾部 ` · M 条失效` 走 danger 色。
class _SummaryLine extends StatelessWidget {
  const _SummaryLine({required this.summary});

  final CollectionSummary summary;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    final base = TextStyle(fontSize: YmFont.small12, height: 1.4, color: c.text2);
    final text = summary.subtitle;
    final split = text.lastIndexOf(' · ');
    final hasBad = summary.invalidCount > 0 &&
        summary.invalidCount < summary.total &&
        split > 0;
    if (!hasBad) {
      return Text(
        text,
        style: base,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: text.substring(0, split)),
          TextSpan(
            text: text.substring(split),
            style: base.copyWith(color: c.danger),
          ),
        ],
      ),
      style: base,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// 封面占位块：46×62、8 圆角、品牌淡底 + 名字首字。
/// 合集没有封面图（coverTid 是帖子 id，不是图），所以这是占位而不是图片。
class _Cover extends StatelessWidget {
  const _Cover({required this.letter, required this.seed, this.file});

  final String letter;
  final int seed;
  final File? file;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    final palette = <(Color, Color)>[
      (c.brandTint, c.tint2Text),
      (c.fill, c.text3),
      (c.tint2, c.tint2Text),
    ];
    final pair = palette[seed.abs() % palette.length];
    return Container(
      width: 46,
      height: 62,
      padding: file == null ? const EdgeInsets.only(bottom: 6) : EdgeInsets.zero,
      alignment: file == null ? Alignment.bottomCenter : Alignment.center,
      decoration: BoxDecoration(
        color: pair.$1,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.borderWeak),
      ),
      child: file == null
          ? Text(
              letter,
              style: TextStyle(
                fontSize: YmFont.micro11,
                fontWeight: FontWeight.w700,
                color: pair.$2,
              ),
            )
          : ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: Image.file(
                file!,
                width: 44,
                height: 60,
                fit: BoxFit.cover,
                // 图坏了 / 读不出来就回到首字块，不留一个空框。
                errorBuilder: (_, _, _) => Center(
                  child: Text(
                    letter,
                    style: TextStyle(
                      fontSize: YmFont.micro11,
                      fontWeight: FontWeight.w700,
                      color: pair.$2,
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

/// 组头：▼（折叠时转 -90°）+ 组名 + 右侧条数。整行可点。
@immutable
class YmCollectionGroupRow extends StatelessWidget {
  const YmCollectionGroupRow({
    super.key,
    required this.name,
    required this.count,
    required this.collapsed,
    required this.onTap,
    this.onEditor,
  });

  final String name;
  final int count;
  final bool collapsed;
  final VoidCallback onTap;

  /// 组头的次要动作入口（长按 / 触点由宿主给）。本期由长按触发。
  final VoidCallback? onEditor;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    return YmPressable(
      kind: YmPressKind.row,
      radius: BorderRadius.zero,
      onTap: onTap,
      onLongPress: onEditor,
      child: Padding(
        // 纵向间距由列表给（顶栏到首块 14、组与组之间 14），这里只留组头自己
        // 与下方卡片的 4。
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 4),
        child: Row(
          children: [
            AnimatedRotation(
              // 与搜索页「类别」那枚展开钮同一件：收起朝下，展开翻 π 朝上。
              turns: collapsed ? 0 : 0.5,
              duration: YmMotion.chevron,
              curve: Curves.easeOut,
              child: YmGlyph.lineExpandChevron(color: c.text2),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                name,
                style: TextStyle(
                  fontSize: YmFont.sub13,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.2,
                  color: c.textStrong,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '共 $count 条',
              style: TextStyle(fontSize: YmFont.micro11, color: c.text3),
            ),
          ],
        ),
      ),
    );
  }
}

/// 条目行：序号（两位）+ 标题 + 右侧状态。
///
/// 失效行整体灰显，右侧给「失效」标 + 「移除」，**不静默消失**。
@immutable
class YmCollectionEntryRow extends StatelessWidget {
  const YmCollectionEntryRow({
    super.key,
    required this.index,
    required this.title,
    required this.state,
    required this.stateText,
    this.onTap,
    this.onLongPress,
    this.onRemove,
    this.selectionMode = false,
    this.selected = false,
  });

  /// 合集内全局序号（1 起），渲染成两位数字。
  final int index;
  final String title;
  final CollectionEntryState state;
  final String stateText;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onRemove;

  /// 选择模式：行首多一枚勾选圈，点行只勾选、不打开帖子。
  final bool selectionMode;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    final invalid = state == CollectionEntryState.invalid;
    final reading = state == CollectionEntryState.reading;
    final titleColor = invalid ? c.text3 : c.text;

    return YmPressable(
      kind: YmPressKind.row,
      radius: BorderRadius.zero,
      onTap: onTap,
      onLongPress: onLongPress,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            if (selectionMode) ...[
              SizedBox(
                height: YmSelectMetrics.checkSlot,
                child: Center(
                  child: YmSelectionCheck(selected: selected),
                ),
              ),
              const SizedBox(width: 10),
            ],
            SizedBox(
              width: 24,
              child: Text(
                index.toString().padLeft(2, '0'),
                style: TextStyle(
                  fontSize: YmFont.micro11,
                  fontWeight: FontWeight.w700,
                  color: c.text3,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                style: TextStyle(fontSize: YmFont.body14, color: titleColor),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            if (invalid) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: c.errorBg,
                  borderRadius: BorderRadius.circular(YmRadius.pill),
                ),
                child: Text(
                  '失效',
                  style: TextStyle(
                    fontSize: YmFont.micro11,
                    fontWeight: FontWeight.w700,
                    color: c.errorText,
                  ),
                ),
              ),
              if (onRemove != null) ...[
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: onRemove,
                  behavior: HitTestBehavior.opaque,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      '移除',
                      style: TextStyle(
                        fontSize: YmFont.micro11,
                        fontWeight: FontWeight.w700,
                        color: c.brandInk,
                      ),
                    ),
                  ),
                ),
              ],
            ] else
              Text(
                stateText,
                style: TextStyle(
                  fontSize: YmFont.small12,
                  color: reading ? c.text2 : c.text3,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 最近更新时间：今天出时刻，昨天出「昨天」，更早出「M/D」。
String _recentTime(int ms) {
  if (ms <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  String dayKey(DateTime d) => '${d.year}-${d.month}-${d.day}';
  if (dayKey(dt) == dayKey(now)) {
    return '${dt.hour.toString().padLeft(2, '0')}:'
        '${dt.minute.toString().padLeft(2, '0')}';
  }
  final yesterday = now.subtract(const Duration(days: 1));
  if (dayKey(dt) == dayKey(yesterday)) return '昨天';
  return '${dt.month}/${dt.day}';
}
