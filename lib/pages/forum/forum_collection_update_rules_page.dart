import 'package:flutter/material.dart';

import '../../data/forum/forum_collection.dart';
import '../../data/forum/forum_external_source.dart' show isExternalSourceUrl;
import '../../design/theme.dart';
import '../../design/tokens.dart';
import '../../design/widgets/button.dart';
import '../../design/widgets/fields.dart';
import '../../design/widgets/glyph.dart';
import '../../design/widgets/selection.dart'
    show YmSelectAction, YmSelectActionKind, YmTopBarAction;
import '../../design/widgets/sheet.dart';
import '../../design/widgets/toast.dart';
import '../../design/widgets/top_bar.dart';
import 'forum_collection_sheets.dart'
    show showCollectionTargetGroupSheet, YmSheetInput, ymUpdateGroupLabel;

/// 排除词的分隔：顿号、半角/全角逗号、换行。**不认空格** ——
/// 书名里本来就可能带空格（`若能 成为你`），按空格切会把一个词拆成两个。
List<String> ymParseExcludeWords(String raw) => <String>[
      for (final part in raw.split(RegExp(r'[、,，\r\n]+')))
        if (part.trim().isNotEmpty) part.trim(),
    ];

/// 更新规则页：一条合集可以挂多条规则，整页改完一次保存。
///
/// 规则**按数组顺序执行**：同一条新帖只归第一条命中它的规则（页面顶部有这句说明）。
/// 数据面沿用 [UpdateRule]，这里只做草稿与校验；关键词为空的卡片保存时直接丢弃。
class ForumCollectionUpdateRulesPage extends StatefulWidget {
  const ForumCollectionUpdateRulesPage({super.key, required this.collectionId});

  final String collectionId;

  @override
  State<ForumCollectionUpdateRulesPage> createState() =>
      _ForumCollectionUpdateRulesPageState();
}

class _ForumCollectionUpdateRulesPageState
    extends State<ForumCollectionUpdateRulesPage> {
  late final List<_RuleDraft> _drafts;

  /// 更新源输入（tid 或帖子链接）。空 = 没有源；保存时清空 = 退订。
  late final TextEditingController _source;

  /// 打开这一页时的规则快照。预填的关键词算在快照里 ——
  /// 用户不动任何东西就返回，不该被问「放弃修改」。
  late final List<UpdateRule> _initial;

  /// 打开时的更新源 tid（已收敛成 tid）。与 [_source] 的解析结果比较判脏。
  late final String _initialSource;

  /// 竖向滚动条要能拖，就得有位置可指：全局 [YmScrollBehavior] 对没有
  /// controller 的滚动块不出条。
  final ScrollController _scroll = ScrollController();

  Collection? get _collection =>
      ForumCollectionStore.instance.byId(widget.collectionId);

  @override
  void initState() {
    super.initState();
    final c = _collection;
    final existing = c?.updateRules ?? const <UpdateRule>[];
    _drafts = <_RuleDraft>[
      for (final rule in existing) _RuleDraft.of(rule),
    ];
    _initialSource = c?.updateSourceTid.trim() ?? '';
    _source = TextEditingController(text: _initialSource);
    if (_drafts.isEmpty && _initialSource.isEmpty) {
      // 没源也没规则时先摆一张空卡：关键词预填书名，用户点「保存」才算建立规则。
      // 有更新源时不摆：规则区照实显示，空就是空。
      _drafts.add(_RuleDraft.empty(
        keyword: defaultUpdateKeywordFor(c ?? const Collection(id: '')) ?? '',
        chaptersOnly: _defaultChaptersOnly,
      ));
    }
    _initial = _rules;
  }

  /// 新规则的「只要话数」默认：分享 / 资源类没有话数，默认关。
  bool get _defaultChaptersOnly {
    final kind = _collection?.kind.trim() ?? '';
    return kind != '分享' && kind != '资源';
  }

  @override
  void dispose() {
    _source.dispose();
    for (final draft in _drafts) {
      draft.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  /* ------------------------------ 草稿 ------------------------------ */

  /// 当前草稿能落库的那些规则（空关键词的丢弃）。
  List<UpdateRule> get _rules => <UpdateRule>[
        for (final draft in _drafts) ?draft.toRule(),
      ];

  /// 输入框里的更新源收敛成「源标识」：空 = 退订；认不出 = null（保存时提示）。
  ///
  /// 两种形态并存：论坛链接 / tid 收敛成纯 tid；`http(s)://` 开头的原样保留
  /// ——站外页面没有 tid，靠绝对链接定位（抓取侧按形态分流）。
  String? get _resolvedSource {
    final raw = _source.text.trim();
    if (raw.isEmpty) return '';
    if (isExternalSourceUrl(raw)) {
      final uri = Uri.tryParse(raw);
      if (uri == null || uri.host.isEmpty) return null;
      return raw;
    }
    return const YamiboTidResolver().resolve(raw)?.tid;
  }

  bool get _rulesDirty {
    final next = _rules;
    if (next.length != _initial.length) return true;
    for (var i = 0; i < next.length; i++) {
      if (!_sameRule(next[i], _initial[i])) return true;
    }
    return false;
  }

  bool get _sourceDirty => _resolvedSource != _initialSource;

  bool get _dirty => _rulesDirty || _sourceDirty;

  static bool _sameRule(UpdateRule a, UpdateRule b) =>
      a.keyword == b.keyword &&
      a.authorName == b.authorName &&
      a.chaptersOnly == b.chaptersOnly &&
      a.targetGroupId == b.targetGroupId &&
      a.exclude.length == b.exclude.length &&
      List<String>.generate(a.exclude.length, (i) => a.exclude[i])
          .every((w) => b.exclude.contains(w));

  /// 能不能保存：有改动，或者「本来就没有规则、这张卡已经填得像条规则」。
  /// 后者是为了让预填关键词的第一张卡可以直接保存，而不必先随便改一个字。
  bool get _canSave {
    if (_dirty) return true;
    final stored = _collection?.updateRules ?? const <UpdateRule>[];
    return stored.isEmpty && _rules.isNotEmpty;
  }

  void _addRule() {
    setState(() => _drafts.add(_RuleDraft.empty(chaptersOnly: _defaultChaptersOnly)));
  }

  void _removeRule(int index) {
    setState(() {
      _drafts.removeAt(index).dispose();
    });
  }

  /* ------------------------------ 保存 / 放弃 ------------------------------ */

  void _save() {
    final c = _collection;
    if (c == null) return;
    final tid = _resolvedSource;
    if (tid == null) {
      showYmToast(context, '认不出帖子链接或 tid');
      return;
    }
    if (_canSave) {
      if (_sourceDirty) {
        ForumCollectionStore.instance.setUpdateSource(c.id, tid);
      }
      // 没有改动、只是「预填卡直接保存」时也要落规则；纯改源不连带碰规则，
      // 免得把合集的 updatedAt 顶到书架最前。
      final prefillSave =
          c.updateRules.isEmpty && _rules.isNotEmpty && _initialSource.isEmpty;
      if (_rulesDirty || prefillSave) {
        ForumCollectionStore.instance.setUpdateRules(c.id, _rules);
      }
    }
    Navigator.of(context).pop();
  }

  Future<void> _confirmDiscard() async {
    final ok = await showYmConfirm(
      context,
      title: '放弃修改',
      content: '这一页的更新源与规则都不会保存。',
      confirmText: '放弃',
      danger: true,
    );
    if (ok != true || !mounted) return;
    Navigator.of(context).pop();
  }

  /* ------------------------------ 渲染 ------------------------------ */

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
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
              title: '更新规则',
              trailing: YmTopBarAction(
                label: '保存',
                enabled: _canSave,
                onTap: _canSave ? _save : null,
              ),
            ),
            Expanded(
              child: ListView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
                children: [
                  Text(
                    '查找未收录的新帖，按规则自动归入合集。\n'
                    '多条规则将按顺序查询，每条帖子仅会被命中一次。',
                    style: TextStyle(
                      fontSize: YmFont.small12,
                      height: 1.65,
                      color: c.text2,
                    ),
                  ),
                  Container(
                    margin: const EdgeInsets.only(top: 14),
                    padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
                    decoration: BoxDecoration(
                      color: c.card,
                      borderRadius: BorderRadius.circular(YmRadius.box),
                    ),
                    child: YmField(
                      label: '更新源',
                      margin: EdgeInsets.zero,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          YmSheetInput(
                            controller: _source,
                            hint: '帖子链接或 tid',
                            autofocus: false,
                            onChanged: (_) => setState(() {}),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '检查更新时会先看这个帖子有没有新内容。',
                            style: TextStyle(
                              fontSize: YmFont.small12,
                              height: 1.5,
                              color: c.text3,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_drafts.isEmpty && _source.text.trim().isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 14),
                      child: Text(
                        '还没有规则。加一条后，菜单里的「检查更新」就能用。',
                        style: TextStyle(
                          fontSize: YmFont.small12,
                          height: 1.6,
                          color: c.text3,
                        ),
                      ),
                    ),
                  for (var i = 0; i < _drafts.length; i++)
                    _RuleCard(
                      index: i,
                      draft: _drafts[i],
                      collection: _collection,
                      onRemove: () => _removeRule(i),
                      onChanged: () => setState(() {}),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: YmButton(
                      label: '加一条规则',
                      kind: YmButtonKind.tint,
                      expanded: true,
                      onTap: _addRule,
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

/// 一条规则的草稿。控制器与布尔值都留在这里，保存时才变成 [UpdateRule]。
class _RuleDraft {
  _RuleDraft({
    required this.keyword,
    required this.exclude,
    required this.author,
    required this.chaptersOnly,
    this.targetGroupId,
  });

  factory _RuleDraft.of(UpdateRule rule) => _RuleDraft(
        keyword: TextEditingController(text: rule.keyword),
        exclude: TextEditingController(text: rule.exclude.join('、')),
        author: TextEditingController(text: rule.authorName),
        chaptersOnly: rule.chaptersOnly,
        targetGroupId: rule.targetGroupId,
      );

  factory _RuleDraft.empty({String keyword = '', bool chaptersOnly = true}) =>
      _RuleDraft(
        keyword: TextEditingController(text: keyword),
        exclude: TextEditingController(),
        author: TextEditingController(),
        chaptersOnly: chaptersOnly,
      );

  final TextEditingController keyword;
  final TextEditingController exclude;
  final TextEditingController author;
  bool chaptersOnly;
  String? targetGroupId;

  /// 关键词为空 = 这张卡还没填完，保存时丢弃。
  UpdateRule? toRule() {
    final kw = keyword.text.trim();
    if (kw.isEmpty) return null;
    return UpdateRule(
      keyword: kw,
      exclude: ymParseExcludeWords(exclude.text),
      authorName: author.text.trim(),
      chaptersOnly: chaptersOnly,
      targetGroupId: targetGroupId,
    );
  }

  void dispose() {
    keyword.dispose();
    exclude.dispose();
    author.dispose();
  }
}

/// 一张规则卡：卡头（规则 N + 删除）与四个字段。
class _RuleCard extends StatelessWidget {
  const _RuleCard({
    required this.index,
    required this.draft,
    required this.collection,
    required this.onRemove,
    required this.onChanged,
  });

  final int index;
  final _RuleDraft draft;
  final Collection? collection;
  final VoidCallback onRemove;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    final groups = collection?.groups ?? const <CollectionGroup>[];
    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(YmRadius.box),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '规则 ${index + 1}',
                  style: c.sub13Strong.copyWith(color: c.text2),
                ),
              ),
              // 文字动作走 dim .6（P-05），删除用 danger 档。
              Transform.translate(
                offset: const Offset(8, 0),
                child: YmSelectAction(
                  label: '删除',
                  kind: YmSelectActionKind.delete,
                  onTap: onRemove,
                ),
              ),
            ],
          ),
          YmField(
            label: '关键词',
            margin: EdgeInsets.zero,
            child: YmSheetInput(
              controller: draft.keyword,
              hint: '作品名，如 若能成为你',
              autofocus: false,
              onChanged: (_) => onChanged(),
            ),
          ),
          YmField(
            label: '追加到',
            child: YmPickerField(
              value: ymUpdateGroupLabel(
                Collection(id: '', groups: groups),
                draft.targetGroupId,
              ),
              placeholder: '第一个分组',
              trailing: YmGlyph.lineExpandChevron(color: c.text2),
              onTap: () async {
                final picked = await showCollectionTargetGroupSheet(
                  context,
                  groups: groups,
                );
                if (picked == null) return;
                draft.targetGroupId = picked.isEmpty ? null : picked;
                onChanged();
              },
            ),
          ),
          YmField(
            label: '排除词',
            child: YmSheetInput(
              controller: draft.exclude,
              hint: '标题含其中任一个就跳过，用、或逗号分隔',
              autofocus: false,
              onChanged: (_) => onChanged(),
            ),
          ),
          YmField(
            label: '作者',
            child: YmSheetInput(
              controller: draft.author,
              hint: '留空 = 不限作者',
              autofocus: false,
              onChanged: (_) => onChanged(),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '只要话数',
                    style: c.sub13Strong.copyWith(color: c.text2, height: 1.3),
                  ),
                ),
                // 开关配色照资产 `SlateSwitchRow`（card 拇指 / brand 轨 / fill 轨）。
                Switch(
                  value: draft.chaptersOnly,
                  onChanged: (v) {
                    draft.chaptersOnly = v;
                    onChanged();
                  },
                  activeThumbColor: c.card,
                  activeTrackColor: c.brand,
                  inactiveThumbColor: c.card,
                  inactiveTrackColor: c.fill,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
