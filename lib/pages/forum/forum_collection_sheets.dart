import 'dart:async' show unawaited;
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/forum/collection_edit_rules.dart';
import '../../data/forum/forum_api.dart' show fetchForumThreadHtml;
import '../../data/forum/forum_collection.dart';
import '../../data/forum/forum_collection_probe.dart';
import '../../data/forum/forum_collection_source.dart';
import '../../data/forum/forum_collection_update.dart';
import '../../data/forum/forum_external_source.dart'
    show fetchExternalSourceHtml, isExternalSourceUrl;
import '../../data/native_bridge.dart';
import '../../design/theme.dart';
import '../../design/text_scale.dart';
import '../../design/tokens.dart';
import '../../design/widgets/button.dart';
import '../../design/pressable.dart';
import '../../design/widgets/chip.dart';
import '../../design/widgets/fields.dart';
import '../../design/widgets/hscroll_fade.dart';
import '../../design/widgets/lists.dart';
import '../../design/widgets/rows.dart';
import '../../design/widgets/selection.dart'
    show YmSelectAction, YmSelectActionKind, YmSelectMetrics, YmSelectionCheck;
import '../../design/widgets/sheet.dart';
import '../../design/widgets/toast.dart';


/* --------------------------- 批量编辑：移动到分组 --------------------------- */

/// 选一个目标分组。返回组 id，取消返回 null。
///
/// 组列表由调用方给（批量编辑页传的是**草稿**里的组名与条数，
/// 不然刚改过还没保存的组名在弹层里会显示旧的）。
Future<String?> showCollectionMoveTargetSheet(
  BuildContext context, {
  required List<({String id, String name, int count})> groups,
  required int count,
}) {
  return showYmSheet<String>(
    context,
    builder: (ctx) => _SheetBody(
      children: [
        YmSheetHeader(title: '移动到分组', subtitle: '已选 $count 条，追加到所选分组的末尾'),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.5,
          ),
          child: _SheetYScroll(
            child: YmCardList(
              margin: EdgeInsets.zero,
              children: [
                for (final g in groups)
                  Builder(
                    builder: (rowCtx) => YmActionRow(
                      title: g.name.isEmpty ? '未分组' : g.name,
                      value: '共 ${g.count} 条',
                      onTap: () => Navigator.of(rowCtx).pop(g.id),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

/* --------------------------- 批量编辑：正则改名 --------------------------- */

/// 正则改名的弹层。返回规则，取消返回 null。
///
/// 规则只描述「怎么算新名字」，套用到哪几条由调用方决定 —— 弹层不碰数据。
Future<CollectionRenameRule?> showCollectionRenameSheet(
  BuildContext context, {
  required List<String> samples,
  required int count,
}) {
  final pattern = TextEditingController();
  final replacement = TextEditingController();
  final start = TextEditingController(text: '1');
  var descending = false;

  CollectionRenameRule ruleOf() => CollectionRenameRule(
        pattern: pattern.text.trim(),
        replacement: replacement.text,
        startNumber: int.tryParse(start.text.trim()) ?? 1,
        // 补零宽度取「开始数字」框里键入的字符数：写 01 就得到 01、02。
        padWidth: start.text.replaceAll(RegExp(r'[^0-9]'), '').length,
        descending: descending,
      );

  return showYmSheet<CollectionRenameRule>(
    context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final rule = ruleOf();
        // 序号在哪些规则下真的参与：整名替换（匹配为空），或替换模板里写了 {n}。
        // 填了正则又不含 {n} 时只做字面替换，序号、补零、方向全都不生效。
        final numbering =
            pattern.text.trim().isEmpty || replacement.text.contains('{n}');
        final preview = samples.isEmpty
            ? ''
            : ymRenamePreviewLine(samples.first, rule, total: count);
        return _SheetBody(
          children: [
            // 底部有「取消 / 应用」，头部不再挂关闭钮（重复出口）。
            YmSheetHeader(
              title: '批量重命名',
              showClose: false,
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: SizedBox(
                width: double.infinity,
                child: YmHScrollFade(
                  spacing: 8,
                  children: [
                    for (final preset in kCollectionRenamePresets)
                      YmChip(
                        style: YmChipStyle.line,
                        pressKind: YmPressKind.solid,
                        label: preset.label,
                        active: pattern.text.trim() == preset.pattern &&
                            replacement.text == preset.replacement &&
                            start.text.trim() == preset.startText,
                        onTap: () => setState(() {
                          pattern.text = preset.pattern;
                          replacement.text = preset.replacement;
                          start.text = preset.startText;
                        }),
                      ),
                  ],
                ),
              ),
            ),
            _RuleRow(
              label: '匹配',
              child: YmSheetInput(
                controller: pattern,
                hint: '正则，如 第(\\d+)话；留空 = 整名替换',
                onChanged: (_) => setState(() {}),
              ),
            ),
            if (!rule.patternValid)
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 6, 0, 0),
                child: Text(
                  '正则写错了，检查括号与转义。',
                  style: TextStyle(
                    fontSize: YmFont.small12,
                    color: YmScope.of(ctx).colors.danger,
                  ),
                ),
              ),
            _RuleRow(
              label: '替换为',
              child: YmSheetInput(
                controller: replacement,
                hint: r'如 第{n}话；{n} 是序号，$1 是捕获组',
                onChanged: (_) => setState(() {}),
              ),
            ),
            _RuleRow(
              label: '开始数字',
              child: YmSheetInput(
                controller: start,
                hint: '1',
                enabled: numbering,
                onChanged: (_) => setState(() {}),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(
                children: [
                  Text(
                    '编号方向',
                    style: TextStyle(
                      fontSize: YmFont.small12,
                      color: YmScope.of(ctx).colors.text2,
                    ),
                  ),
                  const SizedBox(width: 10),
                  for (final down in <bool>[false, true]) ...[
                    YmChip(
                      style: YmChipStyle.line,
                      pressKind: YmPressKind.solid,
                      label: down ? '递减' : '递增',
                      active: descending == down,
                      enabled: numbering,
                      onTap: () => setState(() => descending = down),
                    ),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
            if (preview.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  decoration: BoxDecoration(
                    color: YmScope.of(ctx).colors.card,
                    borderRadius: BorderRadius.circular(YmRadius.ctrl),
                  ),
                  // 只给一条、允许换行：要看得清覆盖后的完整名字。
                  child: Text(
                    preview,
                    style: TextStyle(
                      fontSize: YmFont.small12,
                      height: 1.6,
                      color: YmScope.of(ctx).colors.text2,
                    ),
                  ),
                ),
              ),
            _SheetActions(
              cancelText: '取消',
              confirmText: '应用',
              confirmEnabled: rule.isUsable,
              onCancel: () => Navigator.of(ctx).pop(),
              onConfirm: () => Navigator.of(ctx).pop(rule),
            ),
          ],
        );
      },
    ),
  );
}

/// 规则弹层里的一行：左侧固定标签 + 右侧输入框。
class _RuleRow extends StatelessWidget {
  const _RuleRow({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: TextStyle(fontSize: YmFont.small12, color: c.text2),
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/* ------------------------------ 公共壳 ------------------------------ */

/// 弹层内容壳：只做键盘避让（外层壳已经有 14 左右内距与底部安全区）。
///
/// 输入框的弹层必须让出键盘高度，否则面板被键盘盖住一半。
class _SheetBody extends StatelessWidget {
  const _SheetBody({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return AnimatedPadding(
      duration: YmMotion.chevron,
      curve: Curves.easeOut,
      padding: EdgeInsets.only(bottom: bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }
}

/// 弹层里的输入框，**尺寸以资产包为准**（`SlateInput`）：**46 高**、
/// **横向内距 14**（纵向由 46 + 居中表达）、`inputOnCard`、`ctrl` 圆角、
/// 文字 `body14`（行高 1.3）、占位 `text2`、光标 `brandInk`。
///
/// 与搜索框（`SlateSheetSearchBox`，44 / 横向 12 / `inputOnBg`）是两个档，
/// 别看名字像就并成一个。
class YmSheetInput extends StatelessWidget {
  const YmSheetInput({
    super.key,
    required this.controller,
    required this.hint,
    this.maxLines = 1,
    this.minLines,
    this.onChanged,
    this.autofocus = true,
    this.enabled = true,
  });

  final TextEditingController controller;
  final String hint;
  final int maxLines;
  final int? minLines;
  final ValueChanged<String>? onChanged;

  /// 弹层里是唯一输入项，默认抢焦点；页面里同款输入框并排多个时要关掉。
  final bool autofocus;

  /// 禁用：不可编辑、文案退到 `text3`。用于「当前规则用不到这一项」。
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    // 资产里单行与多行是两件：`SlateInput`（46 / 横向 14 / 居中）与
    // `SlateTextArea`（横向 14 + 纵向 14 / 顶部对齐 / 高度由行数决定）。
    // 这里按 maxLines 分档，别用一套 padding 糊两种形态。
    final multiline = maxLines > 1;
    final field = TextField(
      controller: controller,
      autofocus: autofocus && enabled,
      enabled: enabled,
      maxLines: maxLines,
      minLines: minLines,
      onChanged: onChanged,
      textInputAction:
          multiline ? TextInputAction.newline : TextInputAction.done,
      textAlignVertical: multiline ? TextAlignVertical.top : null,
      style: TextStyle(
        fontSize: YmFont.body14,
        height: 1.3,
        color: enabled ? c.text : c.text3,
      ),
      cursorColor: c.brandInk,
      decoration: InputDecoration(
        isDense: true,
        contentPadding: EdgeInsets.zero,
        border: InputBorder.none,
        hintText: hint,
        hintStyle: TextStyle(fontSize: YmFont.body14, height: 1.3, color: c.text2),
      ),
    );
    return Container(
      constraints: const BoxConstraints(minHeight: 46),
      padding: EdgeInsets.symmetric(horizontal: 14, vertical: multiline ? 14 : 0),
      decoration: BoxDecoration(
        // 弹层背景是 sheet 档：输入框用 inputOnCard（打样 .input 同值）。
        // inputOnBg 是页面底色那一档，铺在弹层上会比面板更深一档。
        color: c.inputOnCard,
        borderRadius: BorderRadius.circular(YmRadius.ctrl),
      ),
      // Align 居中：定高盒子里 Container 会把 TextField 顶到上沿（单行时看起来
      // 「文字偏高」），资产件也是用 Align + contentPadding 0 表达到中。
      // 定高件要钳字号（资产 `SlateInput` 同口径）：系统字号拉满会把这 46 撑破。
      child: multiline
          ? YmTextScale.clampFixed(child: field)
          : Align(
              alignment: Alignment.centerLeft,
              child: YmTextScale.clampFixed(child: field),
            ),
    );
  }
}

/// 双按钮：等宽（各占一半），主次只靠颜色区分。
class _SheetActions extends StatelessWidget {
  const _SheetActions({
    required this.cancelText,
    required this.confirmText,
    required this.onCancel,
    required this.onConfirm,
    this.confirmEnabled = true,
  });

  final String cancelText;
  final String confirmText;
  final VoidCallback onCancel;
  final VoidCallback onConfirm;
  final bool confirmEnabled;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
      child: Row(
        children: [
          // 弹层背景是 sheet 档，不用 YmDialogButton：那套是给确认弹窗的
          // card 底设计的（取消 fillPlain 在 sheet 上会比面板更亮，主次反过来）。
          Expanded(
            child: YmButton(
              label: cancelText,
              kind: YmButtonKind.tint,
              expanded: true,
              onTap: onCancel,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: YmButton(
              label: confirmText,
              kind: YmButtonKind.primary,
              expanded: true,
              onTap: confirmEnabled ? onConfirm : null,
            ),
          ),
        ],
      ),
    );
  }
}

/* --------------------------- 命名（新建 / 改名） --------------------------- */

/// 一个输入框 + 两按钮的命名弹层。返回去掉首尾空白的名字，取消返回 null。
Future<String?> showCollectionNameSheet(
  BuildContext context, {
  String title = '新建合集',
  String initial = '',
  String confirmText = '新建',
  String hint = '合集名，可留空',
  String? subtitle,
  int maxLines = 1,
}) {
  final controller = TextEditingController(text: initial);
  return showYmSheet<String>(
    context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => _SheetBody(
        children: [
          // 底部有「取消 / 确认」，头部不再挂关闭钮（重复出口）。
          YmSheetHeader(title: title, subtitle: subtitle, showClose: false),
          YmSheetInput(
            controller: controller,
            hint: hint,
            maxLines: maxLines,
            minLines: maxLines > 1 ? 2 : null,
            onChanged: (_) => setState(() {}),
          ),
          _SheetActions(
            cancelText: '取消',
            confirmText: confirmText,
            onCancel: () => Navigator.of(ctx).pop(),
            onConfirm: () => Navigator.of(ctx).pop(controller.text.trim()),
          ),
        ],
      ),
    ),
  );
}

/* ------------------------------ 添加到合集 ------------------------------ */

/// 帖子页「添加到合集」拉起的选集弹层。
///
/// 有合集时：点一行就加进去；底部一行「新建合集」走命名弹层，建完直接加入。
/// 没有合集时只给命名 +「新建并加入」。
Future<void> showCollectionPickSheet(
  BuildContext context, {
  required String tid,
  required String title,
}) async {
  final store = ForumCollectionStore.instance;

  Future<void> addTo(Collection collection) async {
    final added = store.addEntry(
      collectionId: collection.id,
      tid: tid,
      title: title,
    );
    showYmToast(
      context,
      added ? '已加入「${_nameOf(collection)}」' : '已经在这个合集里',
    );
  }

  Future<void> createAndAdd() async {
    final name = await showCollectionNameSheet(
      context,
      subtitle: title,
      hint: '合集名（可留空，之后再改）',
      confirmText: '新建并加入',
    );
    if (name == null) return;
    final collection = store.createCollection(name: name);
    store.addEntry(
      collectionId: collection.id,
      tid: tid,
      title: title,
    );
    if (!context.mounted) return;
    showYmToast(context, '已加入「${_nameOf(collection)}」');
  }

  if (store.collections.isEmpty) {
    await createAndAdd();
    return;
  }

  await showYmSheet<void>(
    context,
    builder: (ctx) => _SheetBody(
      children: [
        YmSheetHeader(title: '添加到合集', subtitle: title),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.5,
          ),
          child: _SheetYScroll(
            child: YmCardList(
              margin: EdgeInsets.zero,
              children: [
                for (final c in store.collections)
                  Builder(
                    builder: (rowCtx) => YmActionRow(
                      title: _nameOf(c),
                      value: '共 ${c.entryCount} 条',
                      onTap: () {
                        Navigator.of(rowCtx).pop();
                        addTo(c);
                      },
                    ),
                  ),
                YmActionRow(
                  title: '新建合集',
                  onTap: () {
                    Navigator.of(ctx).pop();
                    createAndAdd();
                  },
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

String _nameOf(Collection c) => c.name.isEmpty ? '未命名合集' : c.name;

/* --------------------------- 检查更新：选组 --------------------------- */

/// 组显示名：null = 第一个分组；组名空的叫「未分组」。
String ymUpdateGroupLabel(Collection collection, String? groupId) {
  if (groupId == null) return '第一个分组';
  for (final g in collection.groups) {
    if (g.id == groupId) return g.name.trim().isEmpty ? '未分组' : g.name.trim();
  }
  // 原目标组已经不在了
  return '第一个分组';
}

/// 选目标分组。返回组 id，`''` = 第一个分组，null = 取消。
///
/// 规则页与「追加到」共用；点选即走，所以头部带关闭钮。
Future<String?> showCollectionTargetGroupSheet(
  BuildContext context, {
  required List<CollectionGroup> groups,
}) {
  return showYmSheet<String>(
    context,
    builder: (ctx) => _SheetBody(
      children: [
        const YmSheetHeader(title: '追加到'),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.5,
          ),
          child: _SheetYScroll(
            child: YmCardList(
              margin: EdgeInsets.zero,
              children: [
                Builder(
                  builder: (rowCtx) => YmActionRow(
                    title: '第一个分组',
                    onTap: () => Navigator.of(rowCtx).pop(''),
                  ),
                ),
                for (final g in groups)
                  Builder(
                    builder: (rowCtx) => YmActionRow(
                      title: g.name.trim().isEmpty ? '未分组' : g.name.trim(),
                      value: '共 ${g.entries.length} 条',
                      onTap: () => Navigator.of(rowCtx).pop(g.id),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

/* --------------------------- 检查更新：进行中 --------------------------- */

/// 检查进行中的弹层：这一轮检查在弹层里跑，进度与取消都在这儿。
///
/// 返回本轮结果；用户放弃则返回 null（调用方不能把它当成「已是最新」）。
/// 弹层盖住合集页，检查期间点不到下面的东西；点空白与系统返回都不直接关，
/// 一律先问一句「放弃检查？」——那一问就是唯一的出口。
Future<CollectionUpdateResult?> showCollectionUpdateProgressSheet(
  BuildContext context, {
  required Collection collection,
  required CollectionUpdateChecker checker,
}) {
  return showYmSheet<CollectionUpdateResult>(
    context,
    builder: (_) => _CheckingSheet(collection: collection, checker: checker),
  );
}

class _CheckingSheet extends StatefulWidget {
  const _CheckingSheet({required this.collection, required this.checker});

  final Collection collection;
  final CollectionUpdateChecker checker;

  @override
  State<_CheckingSheet> createState() => _CheckingSheetState();
}

class _CheckingSheetState extends State<_CheckingSheet> {
  late int _total = widget.collection.updateRules.length +
      (widget.collection.updateSourceTid.trim().isEmpty ? 0 : 1);
  int _done = 0;

  /// 用户已经决定放弃：检查器下一次查这个闸就收工，结果不再回传。
  bool _cancelled = false;

  /// 检查跑完时「放弃检查？」正开着：等那一问收场再关弹层。
  /// 否则 `pop` 会关掉最上面那层确认框，弹层反而留在原地。
  bool _asking = false;
  bool _finished = false;
  CollectionUpdateResult? _result;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    CollectionUpdateResult result;
    try {
      result = await widget.checker.check(
        widget.collection,
        onProgress: (done, total) {
          if (!mounted) return;
          setState(() {
            _done = done;
            _total = total;
          });
        },
        shouldStop: () => _cancelled,
      );
    } catch (_) {
      // 检查器自己吞掉每条规则 / 来源的失败，走到这里是意料之外的情况。
      // 关掉弹层按「没拿到结果」处理（不写数据、不下结论），别把用户困在弹层里。
      if (mounted) Navigator.of(context).pop();
      return;
    }
    if (!mounted) return;
    _result = result;
    _finished = true;
    if (_cancelled || _asking) return;
    Navigator.of(context).pop(result);
  }

  Future<void> _askCancel() async {
    if (_cancelled || _asking) return;
    _asking = true;
    final ok = await showYmConfirm(
      context,
      title: '放弃检查？',
      confirmText: '放弃',
      cancelText: '取消',
      danger: true,
    );
    _asking = false;
    if (!mounted) return;
    if (ok == true) {
      _cancelled = true;
      Navigator.of(context).pop();
      return;
    }
    // 不放弃：检查若已经在确认框开着时跑完，这时候才关弹层、把结果交回去。
    if (_finished) Navigator.of(context).pop(_result);
  }

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_askCancel());
      },
      child: _SheetBody(
        children: [
          const YmSheetHeader(title: '检查更新', showClose: false),
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Text(
              '正在检查 ${_done < 1 ? 1 : _done}/$_total',
              style: TextStyle(fontSize: YmFont.body14, color: c.text),
            ),
          ),
          YmButton(
            label: '取消',
            kind: YmButtonKind.tint,
            expanded: true,
            onTap: () => unawaited(_askCancel()),
          ),
        ],
      ),
    );
  }
}

/* --------------------------- 检查更新：结果 --------------------------- */

/// 检查结果：列候选、默认全勾、取消单条，确认后只加入被选中的。
///
/// 返回选中的候选（取消返回 null）。写库由调用方做，弹层不碰数据。
///
/// 关掉弹层只有「取消」一条路：点空白、系统返回、点「取消」都先问一句
/// 「放弃更新？」——勾好的候选不会因为一次误触就没了。
Future<List<CollectionUpdateCandidate>?> showCollectionUpdateSheet(
  BuildContext context,
  Collection collection,
  CollectionUpdateResult result,
) {
  final picked = <String>{for (final c in result.candidates) c.tid};

  return showYmSheet<List<CollectionUpdateCandidate>>(
    context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        Future<void> askLeave() async {
          final ok = await showYmConfirm(
            ctx,
            title: '放弃更新？',
            content: '检查结果将不会保留',
            confirmText: '放弃',
            cancelText: '取消',
            danger: true,
          );
          if (ok != true || !ctx.mounted) return;
          Navigator.of(ctx).pop();
        }

        final allPicked = picked.length == result.candidates.length;
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(askLeave());
          },
          child: _SheetBody(
            children: [
              YmSheetHeader(
                title: '发现 ${result.candidates.length} 条更新',
                // 底部有「取消 / 加入 N 条」，头部不挂关闭钮。
                showClose: false,
                trailing: YmSelectAction(
                  label: allPicked ? '取消全选' : '全选',
                  kind: YmSelectActionKind.selectAll,
                  onTap: () => setState(() {
                    if (allPicked) {
                      picked.clear();
                    } else {
                      picked.addAll(result.candidates.map((c) => c.tid));
                    }
                  }),
                ),
              ),
              if (result.rulesFailed > 0)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    '${result.rulesFailed} 条规则运行失败，可稍后再试',
                    style: TextStyle(
                      fontSize: YmFont.small12,
                      color: YmScope.of(ctx).colors.text3,
                    ),
                  ),
                ),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.5,
                ),
                child: _SheetYScroll(
                  child: YmCardList(
                    margin: EdgeInsets.zero,
                    children: [
                      for (final candidate in result.candidates)
                        _UpdateCandidateRow(
                          candidate: candidate,
                          groupName: ymUpdateGroupLabel(
                            collection,
                            candidate.targetGroupId,
                          ),
                          selected: picked.contains(candidate.tid),
                          onTap: () => setState(() {
                            if (!picked.remove(candidate.tid)) {
                              picked.add(candidate.tid);
                            }
                          }),
                        ),
                    ],
                  ),
                ),
              ),
              _SheetActions(
                cancelText: '取消',
                confirmText: '加入 ${picked.length} 条',
                confirmEnabled: picked.isNotEmpty,
                onCancel: () => unawaited(askLeave()),
                onConfirm: () =>
                    Navigator.of(ctx).pop(<CollectionUpdateCandidate>[
                  for (final c in result.candidates)
                    if (picked.contains(c.tid)) c,
                ]),
              ),
            ],
          ),
        );
      },
    ),
  );
}

/// 结果弹层里的一行：勾选圈 + 标题（两行钳字）+ 命中与落位。
class _UpdateCandidateRow extends StatelessWidget {
  const _UpdateCandidateRow({
    required this.candidate,
    required this.groupName,
    required this.selected,
    required this.onTap,
  });

  final CollectionUpdateCandidate candidate;
  final String groupName;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    final suffix = candidate.targetMissing ? '（原目标组已不存在，放入第一个分组）' : '';
    final origin = candidate.fromSource
        ? '来自更新源'
        : '命中「${candidate.ruleKeyword}」';
    return YmPressable(
      kind: YmPressKind.row,
      radius: BorderRadius.zero,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: YmSelectMetrics.checkSlot,
              child: Center(child: YmSelectionCheck(selected: selected)),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    candidate.title,
                    style: TextStyle(
                      fontSize: YmFont.body14,
                      height: 1.4,
                      color: c.text,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '$origin · 加入「$groupName」$suffix',
                    style: TextStyle(
                      fontSize: YmFont.small12,
                      height: 1.4,
                      color: c.text3,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/* --------------------------- 弹层小件 --------------------------- */

/// 「追加到」那一格用 [YmPickerField]：外观与输入框一致，按压 neutral。

/* ------------------------------ 导出 ------------------------------ */

/// 导出只导结构：不含进度、不含 uid、不含缓存图、不含本地 id。
///
/// 落到系统的「下载/Yamibo/<合集名>.json」：Android 10+ 走 MediaStore，不需要权限。
/// 写不进去（老系统拒了存储权限、通道缺失）时退回「私有目录 + 系统分享」，
/// 保证内容至少能送出去。
Future<void> exportCollection(BuildContext context, Collection c) async {
  final data = const YamiboCollectionCodec().encode(c);
  final json = const JsonEncoder.withIndent('  ').convert(data);
  final fileName = '${_safeFileName(_nameOf(c))}.json';

  final saved = await YmNative.exportFile(name: fileName, content: json);
  if (!context.mounted) return;
  if (saved.ok) {
    await showYmAlert(
      context,
      title: '已导出',
      content: '已保存到「${saved.path}」。',
    );
    return;
  }
  if (saved.error == 'permission') {
    await showYmAlert(
      context,
      title: '需要存储权限',
      content: '这台机器（Android 9 及以下）往「下载」写文件要存储权限。'
          '授权后再导出一次即可。',
    );
    return;
  }

  // 兜底：写进应用自己的目录，再把同一份文本交给系统分享。
  final dir = await YmNative.filesDir();
  var path = '';
  if (dir != null && dir.isNotEmpty) {
    final file = File('$dir${Platform.pathSeparator}ym_collections'
        '${Platform.pathSeparator}$fileName');
    try {
      await file.parent.create(recursive: true);
      await file.writeAsString(json, flush: true);
      path = file.path;
    } catch (_) {
      path = '';
    }
  }
  await YmNative.shareText(json, subject: _nameOf(c));
  if (!context.mounted) return;
  await showYmAlert(
    context,
    title: '已导出',
    content: path.isEmpty
        ? '内容已交给系统分享，可以存到你自己的地方。'
        : '文件：$path\n内容已交给系统分享。',
  );
}

String _safeFileName(String name) {
  final base = name.trim().isEmpty ? '合集' : name.trim();
  return base.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
}

/* ------------------------------ 导入 ------------------------------ */

/// 导入面板里的哨兵：普通输入不会是这个串，用来区分「从帖子导入」这条路。
const String _kImportFromPost = '\u0000import-from-post';

/// 导入：粘 JSON，或粘一堆帖子链接 / tid。
///
/// 判重只看名字（剥副本后缀后比较）：同名弹 T21 让用户确认「仍要新建副本」；
/// 名字不同但内容一样 → 照常导入。**永远新建副本，绝不覆盖。**
Future<void> showCollectionImportSheet(BuildContext context) async {
  final controller = TextEditingController();
  // 剪贴板预填放在面板打开之后：先开面板，读到了再补进去。
  // 打开前先 await 剪贴板会把面板卡住（读不到就一直不开）。
  var askedClipboard = false;
  final input = await showYmSheet<String>(
    context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        if (!askedClipboard) {
          askedClipboard = true;
          WidgetsBinding.instance.addPostFrameCallback((_) async {
            final pasted = await ymReadClipboardText();
            if (!ctx.mounted) return;
            if (controller.text.isNotEmpty) return;
            // 只填「像导入物」的内容：合集 JSON，或能认出 tid 的链接。
            if (!_looksLikeImport(pasted)) return;
            setState(() => controller.text = pasted.trim());
          });
        }
        return _SheetBody(
        children: [
          // 底部有「取消 / 导入」，头部不再挂关闭钮（重复出口）。
          YmSheetHeader(
            title: '导入',
            showClose: false,
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: YmButton(
              label: '从文件选择',
              kind: YmButtonKind.tint,
              expanded: true,
              icon: Icons.folder_open,
              onTap: () async {
                final text = await YmNative.pickTextFile();
                if (!ctx.mounted) return;
                // 取消 / 空文件 / 读失败都留在面板里，不打断粘贴这条路。
                if (text == null || text.trim().isEmpty) return;
                Navigator.of(ctx).pop(text);
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: YmButton(
              label: '从帖子导入',
              kind: YmButtonKind.tint,
              expanded: true,
              onTap: () => Navigator.of(ctx).pop(_kImportFromPost),
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 180),
            child: YmSheetInput(
              controller: controller,
              hint: '{"schema":"yamibo.collection/3", …}',
              maxLines: 8,
              minLines: 4,
              onChanged: (_) => setState(() {}),
            ),
          ),
          _SheetActions(
            cancelText: '取消',
            confirmText: '导入',
            confirmEnabled: controller.text.trim().isNotEmpty,
            onCancel: () => Navigator.of(ctx).pop(),
            onConfirm: () => Navigator.of(ctx).pop(controller.text.trim()),
          ),
        ],
      );
      },
    ),
  );
  if (input == _kImportFromPost) {
    if (!context.mounted) return;
    await showCollectionImportFromPostSheet(context);
    return;
  }
  if (input == null || input.isEmpty || !context.mounted) return;

  final decoded = _decodeImport(input);
  if (decoded == null) {
    await showYmAlert(
      context,
      title: '导入失败',
      content: '这段内容既不是合集 JSON，也没有能认出的帖子链接。',
    );
    return;
  }
  // JSON 导入忠实落分享者的整理结果，不探活；tid 列表建的条目没有标题，
  // 仍要抓取补标题（补数据，不是验有效）。
  await importDecodedCollection(
    context,
    decoded,
    probe: !input.trim().startsWith('{'),
  );
}

/// 从帖子导入：抓帖子首楼里的合集 JSON，导入后把该帖登记为更新源。
///
/// 与「粘贴 tid 列表建合集」是两条路：那边是把一堆链接建成一个合集，
/// 这里是拿帖子**内容**里的分享；不要合并成智能分流。
Future<void> showCollectionImportFromPostSheet(BuildContext context) async {
  final controller = TextEditingController();
  final input = await showYmSheet<String>(
    context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => _SheetBody(
        children: [
          YmSheetHeader(
            title: '从帖子导入',
            showClose: false,
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 180),
            child: YmSheetInput(
              controller: controller,
              hint: '帖子链接或 tid',
              maxLines: 4,
              minLines: 2,
              onChanged: (_) => setState(() {}),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 12),
            child: Text(
              '导入后将以此帖为更新源。',
              style: TextStyle(
                fontSize: YmFont.small12,
                height: 1.5,
                color: YmScope.of(ctx).colors.text3,
              ),
            ),
          ),
          _SheetActions(
            cancelText: '取消',
            confirmText: '导入',
            confirmEnabled: controller.text.trim().isNotEmpty,
            onCancel: () => Navigator.of(ctx).pop(),
            onConfirm: () => Navigator.of(ctx).pop(controller.text.trim()),
          ),
        ],
      ),
    ),
  );
  if (input == null || input.isEmpty || !context.mounted) return;

  // 站外地址（分享页不一定在论坛里）不走论坛单车道，直接抓页面；
  // 更新源原样存 URL，「检查更新」按同一判据分流，两边口径一致。
  final external = isExternalSourceUrl(input);
  final String source;
  if (external) {
    source = input.trim();
  } else {
    final ref = const YamiboTidResolver().resolve(input);
    if (ref == null) {
      await showYmAlert(
        context,
        title: '导入失败',
        content: '认不出帖子链接或 tid。',
      );
      return;
    }
    source = ref.tid;
  }

  showYmToast(context, '正在读取帖子…');
  String html;
  try {
    html = external
        ? await fetchExternalSourceHtml(source)
        : await fetchForumThreadHtml(source);
  } catch (_) {
    if (!context.mounted) return;
    await showYmAlert(
      context,
      title: '导入失败',
      content: '帖子读取失败，稍后再试。',
    );
    return;
  }
  if (!context.mounted) return;

  final decoded = collectionFromThreadHtml(html);
  if (decoded == null) {
    await showYmAlert(
      context,
      title: '导入失败',
      content: '这个帖子里没有找到合集数据。',
    );
    return;
  }
  await importDecodedCollection(context, decoded, sourceTid: source);
}

/// 导入的公共尾巴（书架弹层与帖子页菜单共用）：判重确认 → 建副本 →
/// [probe] 时探活补标题 → 完成提示。
///
/// JSON 导入（文件 / 粘贴 / 帖子）不探活：导入忠实传递分享者的整理结果，
/// 失效判定留给点进条目时的既有机制。只有「粘贴 tid 列表」这条没标题的路
/// 还要抓一次帖子，顺便补标题与失效标记。
Future<void> importDecodedCollection(
  BuildContext context,
  Collection decoded, {
  String sourceTid = '',
  bool probe = false,
}) async {
  // 判重：同名才问。
  final duplicate =
      ForumCollectionStore.instance.hasName(decoded.name) && decoded.name.isNotEmpty;
  if (duplicate && context.mounted) {
    final ok = await showYmConfirm(
      context,
      title: '书架里已经有同名的合集了',
      content: '「${decoded.name}」已经存在。导入会新建一份副本，名字后面加「（导入）」。',
      confirmText: '仍要新建副本',
      cancelText: '取消',
    );
    if (ok != true || !context.mounted) return;
  }

  final imported = ForumCollectionStore.instance.importCollection(decoded);
  if (sourceTid.isNotEmpty) {
    ForumCollectionStore.instance.setUpdateSource(imported.id, sourceTid);
  }

  var invalidCount = 0;
  if (probe) {
    final tids = imported.flatEntries.map((e) => e.tid).toList();
    if (!context.mounted) return;
    if (tids.isNotEmpty) showYmToast(context, '正在核对 ${tids.length} 条…');

    // 一次探测同时拿「失效」与「标题」，不为同一批 tid 再打一遍。
    final results = await probeCollectionAll(tids);
    final invalid = <String>{
      for (final e in results.entries)
        if (e.value.status == CollectionProbeStatus.invalid) e.key,
    };
    invalidCount = invalid.length;
    ForumCollectionStore.instance.replaceInvalid(imported.id, invalid);
    for (final entry in imported.flatEntries) {
      if (entry.title.trim().isNotEmpty) continue;
      final result = results[entry.tid];
      if (result != null && result.status == CollectionProbeStatus.valid) {
        if (result.title.isNotEmpty) {
          ForumCollectionStore.instance
              .renameEntry(imported.id, entry.tid, result.title);
        }
      }
    }
  }

  if (!context.mounted) return;
  final kind = imported.kind.trim();
  await showYmAlert(
    context,
    title: '导入完成',
    content: '新增 1 个合集 · 共 ${imported.entryCount} 条'
        '${probe ? ' · $invalidCount 个失效' : ''}'
        '${kind.isEmpty ? '' : '\n类型：$kind'}'
        '${YamiboCollectionCodec.legacyDecoded ? '\n\n这份文件的格式比较旧，已按旧版结构导入。' : ''}',
  );
}

/// 剪贴板内容是否像导入物：以 `{` 开头的 JSON，或至少有一行能认出 tid。
bool _looksLikeImport(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return false;
  if (trimmed.startsWith('{')) return true;
  return const YamiboTidResolver().resolveAll(trimmed).isNotEmpty;
}

/// 输入解析：先当 JSON，失败再当「一堆链接 / tid」。
Collection? _decodeImport(String input) {
  final text = input.trim();
  if (text.startsWith('{')) {
    try {
      final json = jsonDecode(text);
      if (json is! Map<String, Object?>) return null;
      return const YamiboCollectionCodec().decode(json);
    } on FormatException {
      return null;
    }
  }
  final refs = const YamiboTidResolver().resolveAll(text);
  if (refs.isEmpty) return null;
  final now = DateTime.now().millisecondsSinceEpoch;
  return Collection(
    id: '',
    name: '粘贴的合集',
    groups: <CollectionGroup>[
      CollectionGroup(
        id: 'g1',
        entries: <CollectionEntry>[
          for (final r in refs) CollectionEntry(tid: r.tid),
        ],
      ),
    ],
    origin: CollectionOrigin.imported,
    createdAt: now,
    updatedAt: now,
  );
}

/// 仅供测试：把剪贴板内容当输入解析一遍，验证收敛规则。
@visibleForTesting
Collection? ymDecodeCollectionImport(String input) => _decodeImport(input);

/// 拼一个小标题用的「合集 · 条数」。给页面顶栏副行兜底用。
String ymCollectionSubtitle(CollectionSummary summary) => summary.subtitle;

/// 读剪贴板纯文本。导入面板打开时用它预填。
Future<String> ymReadClipboardText() async {
  try {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    return data?.text ?? '';
  } catch (_) {
    // 剪贴板不可用（无通道 / 系统拒绝）时当作空，不影响手动粘贴。
    return '';
  }
}

/* ------------------------------ 弹层长列表 ------------------------------ */

/// 弹层里的竖向可滚块（外层 `ConstrainedBox` 已经限高）。
///
/// 有状态只为持一个 [ScrollController]：竖向滚动条要能拖，就得有位置可指；
/// 全局 [YmScrollBehavior] 对没有 controller 的滚动块不出条。
class _SheetYScroll extends StatefulWidget {
  const _SheetYScroll({required this.child});

  final Widget child;

  @override
  State<_SheetYScroll> createState() => _SheetYScrollState();
}

class _SheetYScrollState extends State<_SheetYScroll> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        controller: _scroll,
        child: widget.child,
      );
}