import 'package:flutter/material.dart';

import '../../data/forum/forum_collection.dart';
import '../../design/pressable.dart';
import '../../design/theme.dart';
import '../../design/tokens.dart';
import '../../design/widgets/chip.dart';
import '../../design/widgets/fields.dart';
import '../../design/widgets/selection.dart' show YmTopBarAction;
import '../../design/widgets/sheet.dart';
import '../../design/widgets/top_bar.dart';
import 'forum_collection_sheets.dart' show YmSheetInput;

/// 类型的常用值。只作界面上的快捷选择，**不做校验**：输入框里写「广播剧」
/// 一样存得下、一样能再导出，任何白名单都会在往返里吃掉数据。
const List<String> kCollectionKindPresets = <String>['小说', '漫画', '分享', '资源'];

/// 修改合集信息：名称 / 简介 / 类型一次改完。
///
/// 三样都是「内容」，一起保存、一起放弃；跟批量编辑页同一套收尾：
/// 有改动时返回先问「放弃修改」，没改动直接退。
class ForumCollectionInfoPage extends StatefulWidget {
  const ForumCollectionInfoPage({super.key, required this.collectionId});

  final String collectionId;

  @override
  State<ForumCollectionInfoPage> createState() =>
      _ForumCollectionInfoPageState();
}

class _ForumCollectionInfoPageState extends State<ForumCollectionInfoPage> {
  late final TextEditingController _name;
  late final TextEditingController _intro;
  late final TextEditingController _custom;

  /// 竖向滚动条要能拖，就得有位置可指：全局 [YmScrollBehavior] 对没有
  /// controller 的滚动块不出条。
  final ScrollController _scroll = ScrollController();

  /// 当前类型。空 = 未声明。
  String _kind = '';

  /// 新条目加到分组最前还是末尾。
  bool _newEntryAtFront = false;

  /// 「自定义」展开中。已有类型不在预设里时初始就是展开的（比如导入的「广播剧」）。
  bool _customOpen = false;

  Collection? get _collection =>
      ForumCollectionStore.instance.byId(widget.collectionId);

  @override
  void initState() {
    super.initState();
    final c = _collection;
    _kind = c?.kind.trim() ?? '';
    _newEntryAtFront = c?.newEntryAtFront ?? false;
    _customOpen = _kind.isNotEmpty && !kCollectionKindPresets.contains(_kind);
    _name = TextEditingController(text: c?.name ?? '');
    _intro = TextEditingController(text: c?.intro ?? '');
    _custom = TextEditingController(text: _customOpen ? _kind : '');
  }

  @override
  void dispose() {
    _name.dispose();
    _intro.dispose();
    _custom.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool get _dirty {
    final c = _collection;
    if (c == null) return false;
    return _name.text.trim() != c.name ||
        _intro.text.trim() != c.intro ||
        _kind != c.kind ||
        _newEntryAtFront != c.newEntryAtFront;
  }

  /* ------------------------------ 类型 ------------------------------ */

  void _pickPreset(String preset) {
    setState(() {
      // 再点一次取消：空 = 未声明，不写「其他」这种占位值。
      _kind = _kind == preset ? '' : preset;
      if (_kind.isNotEmpty) _customOpen = false;
    });
  }

  void _toggleCustom() {
    setState(() {
      if (_customOpen) {
        _customOpen = false;
        _kind = '';
        return;
      }
      _customOpen = true;
      _kind = _custom.text.trim();
    });
  }

  /* ------------------------------ 保存 / 放弃 ------------------------------ */

  void _save() {
    final c = _collection;
    if (c == null) return;
    if (_dirty) {
      ForumCollectionStore.instance.setInfo(
        c.id,
        name: _name.text,
        intro: _intro.text,
        kind: _kind,
        newEntryAtFront: _newEntryAtFront,
      );
    }
    Navigator.of(context).pop();
  }

  Future<void> _confirmDiscard() async {
    final ok = await showYmConfirm(
      context,
      title: '放弃修改',
      content: '这一页的名称、简介、类型与新条目位置都不会保存。',
      confirmText: '放弃',
      danger: true,
    );
    if (ok != true || !mounted) return;
    Navigator.of(context).pop();
  }

  /* ------------------------------ 渲染 ------------------------------ */

  @override
  Widget build(BuildContext context) {
    final collection = _collection;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_dirty) {
          _confirmDiscard();
        } else {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        body: Column(
          children: [
            YmTopBar(
              leading: const YmBackButton(),
              title: '修改信息',
              trailing: YmTopBarAction(
                label: '保存',
                enabled: _dirty,
                onTap: _dirty ? _save : null,
              ),
            ),
            Expanded(
              child: collection == null
                  ? const SizedBox.shrink()
                  : ListView(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
                      children: [
                        YmField(
                          label: '名称',
                          margin: EdgeInsets.zero,
                          child: YmSheetInput(
                            controller: _name,
                            hint: '合集名，可留空',
                            autofocus: false,
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        YmField(
                          label: '简介',
                          child: YmSheetInput(
                            controller: _intro,
                            hint: '一句说明（可留空）',
                            maxLines: 3,
                            minLines: 2,
                            autofocus: false,
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        YmField(
                          label: '类型',
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  for (final preset in kCollectionKindPresets)
                                    YmChip(
                                      style: YmChipStyle.line,
                                      pressKind: YmPressKind.solid,
                                      label: preset,
                                      active: !_customOpen && _kind == preset,
                                      onTap: () => _pickPreset(preset),
                                    ),
                                  YmChip(
                                    style: YmChipStyle.line,
                                    pressKind: YmPressKind.solid,
                                    label: '自定义',
                                    active: _customOpen,
                                    onTap: _toggleCustom,
                                  ),
                                ],
                              ),
                              // 只点开过自定义才出现输入框，平时不占地方。
                              if (_customOpen) ...[
                                const SizedBox(height: 10),
                                YmSheetInput(
                                  controller: _custom,
                                  hint: '如 广播剧',
                                  onChanged: (text) =>
                                      setState(() => _kind = text.trim()),
                                ),
                              ],
                            ],
                          ),
                        ),
                        YmField(
                          label: '新条目位置',
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  for (final front in <bool>[false, true])
                                    YmChip(
                                      style: YmChipStyle.line,
                                      pressKind: YmPressKind.solid,
                                      label: front ? '分组最前' : '分组末尾',
                                      active: _newEntryAtFront == front,
                                      onTap: () =>
                                          setState(() => _newEntryAtFront = front),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Text(
                                '更新和手动添加的新条目放这里。',
                                style: TextStyle(
                                  fontSize: YmFont.small12,
                                  height: 1.5,
                                  color: YmScope.of(context).colors.text3,
                                ),
                              ),
                            ],
                          ),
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
