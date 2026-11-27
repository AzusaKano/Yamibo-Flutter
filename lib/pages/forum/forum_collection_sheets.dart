import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/collection_prefs.dart';
import '../../data/forum/forum_collection.dart';
import '../../data/forum/forum_collection_probe.dart';
import '../../data/native_bridge.dart';
import '../../design/theme.dart';
import '../../design/tokens.dart';
import '../../design/widgets/button.dart';
import '../../design/widgets/lists.dart';
import '../../design/widgets/rows.dart';
import '../../design/widgets/sheet.dart';
import '../../design/widgets/toast.dart';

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

/// 弹层里的单行输入框（44 高、`inputOnBg`、`YmRadius.ctrl`、body14）。
class _YmInput extends StatelessWidget {
  const _YmInput({
    required this.controller,
    required this.hint,
    this.maxLines = 1,
    this.minLines,
    this.onChanged,
  });

  final TextEditingController controller;
  final String hint;
  final int maxLines;
  final int? minLines;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    return Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        // 弹层背景是 sheet 档：输入框用 inputOnCard（打样 .input 同值）。
        // inputOnBg 是页面底色那一档，铺在弹层上会比面板更深一档。
        color: c.inputOnCard,
        borderRadius: BorderRadius.circular(YmRadius.ctrl),
      ),
      child: TextField(
        controller: controller,
        autofocus: true,
        maxLines: maxLines,
        minLines: minLines,
        onChanged: onChanged,
        textInputAction:
            maxLines > 1 ? TextInputAction.newline : TextInputAction.done,
        style: TextStyle(fontSize: YmFont.body14, color: c.text),
        cursorColor: c.brandInk,
        decoration: InputDecoration(
          isDense: true,
          border: InputBorder.none,
          hintText: hint,
          hintStyle: TextStyle(fontSize: YmFont.body14, color: c.text2),
        ),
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
          YmSheetHeader(title: title, subtitle: subtitle),
          _YmInput(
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

/* ------------------------------ 加入合集 ------------------------------ */

/// 帖子页「加入合集」拉起的选集弹层。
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
        YmSheetHeader(title: '加入合集', subtitle: title),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.5,
          ),
          child: SingleChildScrollView(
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

/* ------------------------------ 导出 ------------------------------ */

/// 导出只导结构：不含进度、不含 uid、不含缓存图、不含本地 id。
///
/// 落两处：本机目录一份 `.json`（`ym_collections/<名字>.json`），同时把同一份
/// 文本交给系统分享 —— 没有文件选择器，分享是把内容送出去的唯一通道。
Future<void> exportCollection(BuildContext context, Collection c) async {
  final data = const YamiboCollectionCodec().encode(c);
  final json = const JsonEncoder.withIndent('  ').convert(data);
  final dir = await YmNative.filesDir();
  var path = '';
  if (dir != null && dir.isNotEmpty) {
    final file = File('$dir${Platform.pathSeparator}ym_collections'
        '${Platform.pathSeparator}${_safeFileName(_nameOf(c))}.json');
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

/// 从文件导入：粘 JSON，或粘一堆帖子链接 / tid。
///
/// 判重只看名字（剥副本后缀后比较）：同名弹 T21 让用户确认「仍要新建副本」；
/// 名字不同但内容一样 → 照常导入。**永远新建副本，绝不覆盖。**
Future<void> showCollectionImportSheet(BuildContext context) async {
  // 预填：剪贴板里已经是合集 JSON 或一串帖子链接时直接填进输入框，
  // 别的内容不填（避免把无关文本塞进面板）。
  final pasted = await ymReadClipboardText();
  if (!context.mounted) return;
  final controller = TextEditingController(
    text: _looksLikeImport(pasted) ? pasted.trim() : '',
  );
  final input = await showYmSheet<String>(
    context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => _SheetBody(
        children: [
          YmSheetHeader(title: '从文件导入', subtitle: '粘贴导出的 JSON，或直接粘帖子链接'),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 180),
            child: _YmInput(
              controller: controller,
              hint: '{"schema":"yamibo.collection/2", …}',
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
      ),
    ),
  );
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
  final tids = imported.flatEntries.map((e) => e.tid).toList();
  if (!context.mounted) return;
  if (tids.isNotEmpty) showYmToast(context, '正在核对 ${tids.length} 条…');

  // 一次探测同时拿「失效」与「标题」，不为同一批 tid 再打一遍。
  final results = await probeCollectionAll(tids);
  final invalid = <String>{
    for (final e in results.entries)
      if (e.value.status == CollectionProbeStatus.invalid) e.key,
  };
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

  if (!context.mounted) return;
  await showYmAlert(
    context,
    title: '导入完成',
    content: '新增 1 个合集・${imported.entryCount} 个条目・${invalid.length} 个失效'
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
  final data = await Clipboard.getData(Clipboard.kTextPlain);
  return data?.text ?? '';
}

/// 开关当前状态（供书架 / 帖子页判断入口是否出现）。
bool get ymCollectionEnabled => YmCollectionPrefs.instance.enabled;
