import 'package:flutter/material.dart';

import '../../data/forum/collection_edit_rules.dart';
import '../../data/forum/forum_collection.dart';
import '../../data/forum/forum_track.dart';
import '../../design/theme.dart';
import '../../design/tokens.dart';
import '../../design/widgets/glyph.dart';
import '../../design/widgets/menu.dart';
import '../../design/widgets/selection.dart' show YmTopBarAction;
import '../../design/widgets/sheet.dart' show showYmConfirm;
import '../../design/widgets/top_bar.dart';
import 'forum_collection_sheets.dart';

/// 批量编辑页：一次把整个合集的顺序与名字排好。
///
/// 页面里的改动**全是草稿**（顺序、组名、条目名都在内存副本里改），
/// 点「保存」才一次性写回 store；有改动时返回先问「放弃修改」。
///
/// 手势分工：组头的拖柄拖整组（组与组之间），条目拖柄只在组内拖；
/// 折叠只收起条目行，不影响拖组。本页的折叠是临时状态，不写进合集。
class ForumCollectionEditPage extends StatefulWidget {
  const ForumCollectionEditPage({super.key, required this.collectionId});

  final String collectionId;

  @override
  State<ForumCollectionEditPage> createState() => _ForumCollectionEditPageState();
}

class _ForumCollectionEditPageState extends State<ForumCollectionEditPage> {
  late List<_GroupDraft> _groups;
  late String _initial;
  String _collectionName = '';

  final GlobalKey _menuKey = GlobalKey();
  bool _menuOpen = false;

  @override
  void initState() {
    super.initState();
    final collection = ForumCollectionStore.instance.byId(widget.collectionId);
    _collectionName = collection?.name ?? '';
    _groups = <_GroupDraft>[
      if (collection != null)
        for (final g in collection.groups)
          _GroupDraft(
            id: g.id,
            name: g.name,
            collapsed: false,
            entries: <_EntryDraft>[
              for (final e in g.entries) _EntryDraft(tid: e.tid, title: e.title),
            ],
          ),
    ];
    _initial = _signature();
  }

  @override
  void dispose() {
    for (final g in _groups) {
      g.dispose();
    }
    super.dispose();
  }

  /* ------------------------------ 草稿状态 ------------------------------ */

  /// 当前草稿的指纹：组顺序、组名、条目顺序、条目名。
  /// 加折叠状态会让「只是折叠了一下」也算改动，所以不含它。
  String _signature() {
    final buffer = StringBuffer();
    for (final g in _groups) {
      buffer.write('${g.id}|${g.name.text.trim()}|');
      for (final e in g.entries) {
        buffer.write('${e.tid}:${e.title.text.trim()},');
      }
      buffer.write(';');
    }
    return buffer.toString();
  }

  bool get _dirty => _signature() != _initial;

  int get _total => _groups.fold<int>(0, (n, g) => n + g.entries.length);

  Set<String> get _selectedTids => <String>{
        for (final g in _groups)
          for (final e in g.entries)
            if (e.selected) e.tid,
      };

  int get _selectedCount => _selectedTids.length;

  /// 输入框空着时按「跟随帖子标题」算，改名前用它做样本才不跑偏。
  String _effectiveName(_EntryDraft e) {
    final typed = e.title.text.trim();
    if (typed.isNotEmpty) return typed;
    return ForumTrackStore.instance.recordOf(e.tid)?.title ?? '';
  }

  void _clearSelection() {
    for (final g in _groups) {
      for (final e in g.entries) {
        e.selected = false;
      }
    }
  }

  bool _groupAllSelected(_GroupDraft g) =>
      g.entries.isNotEmpty && g.entries.every((e) => e.selected);

  bool _groupSomeSelected(_GroupDraft g) =>
      g.entries.any((e) => e.selected) && !_groupAllSelected(g);

  /* ------------------------------ 顶栏菜单 ------------------------------ */

  Future<void> _openMenu() async {
    if (_menuOpen || !mounted) return;
    setState(() => _menuOpen = true);
    final box = _menuKey.currentContext?.findRenderObject();
    final screen = MediaQuery.sizeOf(context);
    double? top;
    double? right;
    if (box is RenderBox && box.attached) {
      final pos = box.localToGlobal(Offset.zero);
      top = pos.dy + box.size.height + 4;
      right = screen.width - pos.dx - box.size.width;
    }
    final selected = _selectedCount;
    final allSelected = _groups.every(_groupAllSelected) &&
        _groups.any((g) => g.entries.isNotEmpty);
    await showYmMenu(
      context,
      placement: YmMenuPlacement(
        top: top ?? screen.height * 0.12,
        right: right ?? 14,
        origin: YmMenuOrigin.topRight,
      ),
      sections: [
        YmMenuSection(
          items: [
            YmMenuItemData(
              label: '移动到分组',
              description: selected == 0 ? '先选中条目' : '已选 $selected 条',
              enabled: selected > 0,
              onTap: _moveToGroup,
            ),
            YmMenuItemData(
              label: '批量改名',
              description: selected == 0 ? '先选中条目' : '正则替换 + 自动编号',
              enabled: selected > 0,
              onTap: _batchRename,
            ),
            YmMenuItemData(
              label: '按名称序号排序',
              description: selected < 2 ? '先选中至少两条' : '只在选中范围内排',
              enabled: selected >= 2,
              onTap: _sortSelectedByNumber,
            ),
          ],
        ),
        YmMenuSection(
          items: [
            YmMenuItemData(
              label: allSelected ? '取消全选' : '全选',
              onTap: _toggleSelectAll,
            ),
            YmMenuItemData(
              label: _groups.any((g) => g.collapsed) ? '全部展开' : '全部收起',
              onTap: _toggleCollapseAll,
            ),
          ],
        ),
      ],
      semanticLabel: '批量编辑操作',
    );
    if (mounted) setState(() => _menuOpen = false);
  }

  void _toggleSelectAll() {
    final allSelected = _groups.every(_groupAllSelected) &&
        _groups.any((g) => g.entries.isNotEmpty);
    setState(() {
      for (final g in _groups) {
        for (final e in g.entries) {
          e.selected = !allSelected;
        }
      }
    });
  }

  void _toggleCollapseAll() {
    final anyCollapsed = _groups.any((g) => g.collapsed);
    setState(() {
      for (final g in _groups) {
        g.collapsed = !anyCollapsed;
      }
    });
  }

  Future<void> _moveToGroup() async {
    if (_selectedCount == 0) return;
    final targetId = await showCollectionMoveTargetSheet(
      context,
      groups: <({String id, String name, int count})>[
        for (final g in _groups)
          (id: g.id, name: g.name.text.trim(), count: g.entries.length),
      ],
      count: _selectedCount,
    );
    if (targetId == null || !mounted) return;
    setState(() {
      final moving = <_EntryDraft>[
        for (final g in _groups)
          for (final e in g.entries)
            if (e.selected) e,
      ];
      for (final g in _groups) {
        g.entries.removeWhere((e) => e.selected);
      }
      for (final g in _groups) {
        if (g.id != targetId) continue;
        g.entries.addAll(moving.map((e) => e..selected = false));
        g.collapsed = false;
      }
    });
  }

  Future<void> _batchRename() async {
    if (_selectedCount == 0) return;
    final samples = <String>[
      for (final g in _groups)
        for (final e in g.entries)
          if (e.selected) _effectiveName(e),
    ];
    final rule = await showCollectionRenameSheet(
      context,
      samples: samples,
      count: samples.length,
    );
    if (rule == null || !mounted) return;
    setState(() {
      var index = 0;
      for (final g in _groups) {
        for (final e in g.entries) {
          if (!e.selected) continue;
          e.title.text = rule.apply(_effectiveName(e), index);
          index++;
        }
      }
    });
  }

  /// 只排选中项：每组内被选中的那几条按名字里的数字重排，
  /// 回填到它们原本占的位置上，未选中的条目原地不动，名字一个字不改。
  void _sortSelectedByNumber() {
    setState(() {
      for (final g in _groups) {
        final slots = <int>[];
        for (var i = 0; i < g.entries.length; i++) {
          if (g.entries[i].selected) slots.add(i);
        }
        if (slots.length < 2) continue;
        final picked = <_EntryDraft>[for (final i in slots) g.entries[i]];
        final order = ymSortEntriesByNumber(<CollectionEntry>[
          for (final e in picked)
            CollectionEntry(tid: e.tid, title: _effectiveName(e)),
        ]);
        for (var k = 0; k < slots.length; k++) {
          g.entries[slots[k]] =
              picked.firstWhere((e) => e.tid == order[k].tid);
        }
      }
    });
  }

  /* ------------------------------ 保存 / 放弃 ------------------------------ */

  Future<void> _save() async {
    if (!_dirty) {
      Navigator.of(context).maybePop();
      return;
    }
    final groups = <CollectionGroup>[
      for (final g in _groups)
        CollectionGroup(
          id: g.id,
          name: g.name.text.trim(),
          entries: <CollectionEntry>[
            for (final e in g.entries)
              CollectionEntry(tid: e.tid, title: e.title.text.trim()),
          ],
        ),
    ];
    ForumCollectionStore.instance.applyEdit(widget.collectionId, groups);
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  Future<void> _confirmDiscard() async {
    final ok = await showYmConfirm(
      context,
      title: '放弃修改',
      content: '这一页的顺序与名称都不会保存。',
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
    final selected = _selectedCount;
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
              title: '批量编辑',
              subtitle: '${_collectionName.isEmpty ? '未命名合集' : _collectionName} · $_total 条',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  YmMenuIconTrigger(
                    key: _menuKey,
                    isOpen: _menuOpen,
                    onTap: _openMenu,
                  ),
                  const SizedBox(width: 4),
                  YmTopBarAction(
                    label: '保存',
                    enabled: _dirty,
                    onTap: _dirty ? _save : null,
                  ),
                ],
              ),
            ),
            if (selected > 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
                child: Row(
                  children: [
                    Text(
                      '已选 $selected 条',
                      style: TextStyle(fontSize: YmFont.small12, color: c.text2),
                    ),
                    const SizedBox(width: 10),
                    GestureDetector(
                      onTap: () => setState(_clearSelection),
                      behavior: HitTestBehavior.opaque,
                      child: Text(
                        '清除',
                        style: TextStyle(
                          fontSize: YmFont.small12,
                          fontWeight: FontWeight.w700,
                          color: c.brandInk,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: ReorderableListView.builder(
                buildDefaultDragHandles: false,
                padding: const EdgeInsets.only(top: 14, bottom: 24),
                itemCount: _groups.length,
                onReorderItem: (oldIndex, newIndex) {
                  setState(() {
                    final g = _groups.removeAt(oldIndex);
                    _groups.insert(newIndex, g);
                  });
                },
                itemBuilder: (_, index) => _groupBlock(index),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _groupBlock(int index) {
    final g = _groups[index];
    return Column(
      key: ValueKey(g.id),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _groupHeader(index, g),
        if (!g.collapsed) _entryCard(g),
      ],
    );
  }

  Widget _groupHeader(int index, _GroupDraft g) {
    final c = YmScope.of(context).colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
      child: Row(
        children: [
          ReorderableDragStartListener(
            index: index,
            child: _dragHandle(c),
          ),
          GestureDetector(
            onTap: () => setState(() => g.collapsed = !g.collapsed),
            behavior: HitTestBehavior.opaque,
            child: SizedBox(
              width: 32,
              height: 32,
              child: Center(
                child: AnimatedRotation(
                  turns: g.collapsed ? -0.25 : 0,
                  duration: YmMotion.chevron,
                  curve: Curves.easeOut,
                  child: YmGlyph(
                    kind: YmGlyphKind.caretDown,
                    size: 10,
                    color: c.text3,
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: TextField(
              controller: g.name,
              onChanged: (_) => setState(() {}),
              style: TextStyle(
                fontSize: YmFont.sub13,
                fontWeight: FontWeight.w800,
                color: c.textStrong,
              ),
              cursorColor: c.brandInk,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
                hintText: '未分组',
                hintStyle: TextStyle(
                  fontSize: YmFont.sub13,
                  fontWeight: FontWeight.w800,
                  color: c.text3,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '共 ${g.entries.length} 条',
            style: TextStyle(fontSize: YmFont.micro11, color: c.text3),
          ),
          const SizedBox(width: 8),
          _SelDot(
            semanticLabel: '全选分组「${g.name.text.isEmpty ? '未分组' : g.name.text}」',
            selected: _groupAllSelected(g),
            partial: _groupSomeSelected(g),
            onTap: () => setState(() {
              final target = !_groupAllSelected(g);
              for (final e in g.entries) {
                e.selected = target;
              }
            }),
          ),
        ],
      ),
    );
  }

  Widget _entryCard(_GroupDraft g) {
    final c = YmScope.of(context).colors;
    if (g.entries.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 4),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(YmRadius.box),
          ),
          child: Text(
            '这个分组还没有条目',
            style: TextStyle(fontSize: YmFont.small12, color: c.text3),
          ),
        ),
      );
    }
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 14),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(YmRadius.box),
      ),
      child: ReorderableListView.builder(
        buildDefaultDragHandles: false,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: g.entries.length,
        onReorderItem: (oldIndex, newIndex) {
          setState(() {
            final e = g.entries.removeAt(oldIndex);
            g.entries.insert(newIndex, e);
          });
        },
        itemBuilder: (_, j) => _entryRow(g, j),
      ),
    );
  }

  Widget _entryRow(_GroupDraft g, int index) {
    final c = YmScope.of(context).colors;
    final e = g.entries[index];
    final trackTitle = ForumTrackStore.instance.recordOf(e.tid)?.title ?? '';
    return Container(
      key: ValueKey('${g.id}:${e.tid}'),
      padding: const EdgeInsets.fromLTRB(6, 6, 14, 6),
      child: Row(
        children: [
          ReorderableDragStartListener(
            index: index,
            child: _dragHandle(c),
          ),
          const SizedBox(width: 2),
          Expanded(
            child: TextField(
              controller: e.title,
              onChanged: (_) => setState(() {}),
              style: TextStyle(fontSize: YmFont.body14, color: c.text),
              cursorColor: c.brandInk,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
                hintText: trackTitle.isEmpty ? '留空则用帖子标题' : trackTitle,
                hintStyle: TextStyle(fontSize: YmFont.body14, color: c.text3),
              ),
            ),
          ),
          const SizedBox(width: 10),
          _SelDot(
            semanticLabel: '选中条目「${_effectiveName(e).isEmpty ? e.tid : _effectiveName(e)}」',
            selected: e.selected,
            partial: false,
            onTap: () => setState(() => e.selected = !e.selected),
          ),
        ],
      ),
    );
  }

  Widget _dragHandle(YmColors c) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: Icon(Icons.drag_handle, size: 20, color: c.text3),
      );
}

/* ------------------------------ 草稿模型 ------------------------------ */

class _GroupDraft {
  _GroupDraft({
    required this.id,
    required String name,
    required this.entries,
    this.collapsed = false,
  }) : name = TextEditingController(text: name);

  final String id;
  final TextEditingController name;
  final List<_EntryDraft> entries;
  bool collapsed;

  void dispose() {
    name.dispose();
    for (final e in entries) {
      e.dispose();
    }
  }
}

class _EntryDraft {
  _EntryDraft({required this.tid, required String title})
      : title = TextEditingController(text: title);

  final String tid;
  final TextEditingController title;
  bool selected = false;

  String get effectiveTitle => title.text.trim();

  void dispose() => title.dispose();
}

/// 选中圈：未选 = 空圈；选中 = 品牌实心 + 勾；部分选中 = 品牌描边 + 短横。
class _SelDot extends StatelessWidget {
  const _SelDot({
    required this.selected,
    required this.partial,
    required this.onTap,
    required this.semanticLabel,
  });

  final bool selected;
  final bool partial;
  final VoidCallback onTap;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    return Semantics(
      button: true,
      label: semanticLabel,
      selected: selected,
      child: GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        width: YmLayout.hitMin,
        height: YmLayout.hitMin,
        child: Center(
          child: Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: selected ? c.brand : (partial ? c.brandTint : Colors.transparent),
              border: Border.all(
                color: selected ? c.brand : c.text3,
                width: selected ? 0 : 1.5,
              ),
            ),
            child: selected
                ? Icon(Icons.check, size: 14, color: Colors.white)
                : (partial
                    ? Center(
                        child: Container(
                          width: 8,
                          height: 2,
                          color: c.brand,
                        ),
                      )
                    : null),
          ),
        ),
      ),
      ),
    );
  }
}
