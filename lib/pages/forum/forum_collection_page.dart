import 'dart:async' show unawaited;

import 'package:flutter/material.dart';

import '../../data/forum/forum_collection.dart';
import '../../data/forum/forum_collection_cover.dart';
import '../../data/forum/forum_collection_probe.dart';
import '../../data/forum/forum_collection_update.dart';
import '../../data/forum/forum_track.dart';
import '../../design/theme.dart';
import '../../design/tokens.dart';
import '../../design/widgets/forum/forum_collection_row.dart';
import '../../design/widgets/lists.dart' show YmCardList;
import '../../design/widgets/menu.dart';
import '../../design/widgets/selection.dart'
    show YmSelectAction, YmSelectActionKind, YmSelectBar, YmTopBarAction;
import '../../design/widgets/sheet.dart';
import '../../design/widgets/state_view.dart';
import '../../design/widgets/toast.dart';
import '../../design/widgets/top_bar.dart';
import '../routes.dart' show ymPush;
import 'forum_collection_edit_page.dart';
import 'forum_collection_sheets.dart';
import 'forum_thread_page.dart' show ForumThreadPage;

/// 合集内页：组头（可折叠）+ 条目行，序号是合集内全局顺序。
///
/// 进度全部来自 [ForumTrackStore]（`readerToc*`），本页不存第二套进度。
/// 失效条目灰显保留、可单独移除，判定见 [probeCollectionTid]；
/// 进内页**不自动联网**，只有导入时的批量核对与行上的「重试」会发探测请求。
class ForumCollectionPage extends StatefulWidget {
  const ForumCollectionPage({
    super.key,
    required this.collectionId,
    this.updateChecker,
  });

  final String collectionId;

  /// 检查更新的执行者。界面测试注入假实现，真机走默认（真搜论坛）。
  final CollectionUpdateChecker? updateChecker;

  @override
  State<ForumCollectionPage> createState() => _ForumCollectionPageState();
}

class _ForumCollectionPageState extends State<ForumCollectionPage> {
  final GlobalKey _menuKey = GlobalKey();
  bool _menuOpen = false;

  /// 正在重试的条目（防连点）。
  final Set<String> _retrying = <String>{};

  /// 选择模式：只做「移出合集」。改名 / 排序 / 移动都在批量编辑页。
  bool _selecting = false;
  final Set<String> _selected = <String>{};

  /// 检查更新：进行中时顶栏 ⋯ 换成「检查中 2/3」。
  bool _checking = false;
  int _checkingDone = 0;
  int _checkingTotal = 0;

  /// 60 秒连点锁的起点（0 = 没检查过）。
  int _lastCheckAt = 0;

  CollectionUpdateChecker get _checker =>
      widget.updateChecker ?? ForumCollectionUpdateChecker();

  @override
  void initState() {
    super.initState();
    // 进内页顺手抓一次封面：书架不批量拉图，只读本机已有的。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(refreshCollectionCover(widget.collectionId));
    });
  }

  Collection? get _collection => ForumCollectionStore.instance.byId(widget.collectionId);

  /* ------------------------------ 顶栏菜单 ------------------------------ */

  Future<void> _openMenu() async {
    final collection = _collection;
    if (collection == null || _menuOpen || !mounted) return;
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
              label: '改合集名',
              onTap: () => _renameCollection(collection),
            ),
            YmMenuItemData(
              label: '改简介',
              onTap: () => _editIntro(collection),
            ),
            YmMenuItemData(
              label: '新建分组',
              onTap: () => _newGroup(collection),
            ),
            YmMenuItemData(
              label: '批量编辑',
              description: '排序、改名、编号',
              onTap: () => ymPush(
                context,
                ForumCollectionEditPage(collectionId: collection.id),
              ),
            ),
            // 两行常驻、顺序固定：没有规则时只灰掉「检查更新」，不藏入口。
            YmMenuItemData(
              label: '检查更新',
              enabled: collection.updateRules.isNotEmpty,
              description: collection.updateRules.isEmpty ? '先设置更新规则' : null,
              onTap: () => _checkUpdate(collection),
            ),
            YmMenuItemData(
              label: '设置更新规则',
              onTap: () => _editUpdateRules(collection),
            ),
            YmMenuItemData(
              label: '选择条目',
              enabled: collection.entryCount > 0,
              onTap: () => setState(() => _selecting = true),
            ),
          ],
        ),
        YmMenuSection(
          items: [
            YmMenuItemData(
              label: '导出为文件',
              onTap: () => exportCollection(context, collection),
            ),
            YmMenuItemData(
              label: '删除合集',
              danger: true,
              onTap: () => _deleteCollection(collection),
            ),
          ],
        ),
      ],
      semanticLabel: '合集操作',
    );
    if (mounted) setState(() => _menuOpen = false);
  }

  Future<void> _renameCollection(Collection collection) async {
    final name = await showCollectionNameSheet(
      context,
      title: '改合集名',
      initial: collection.name,
      confirmText: '保存',
      hint: '合集名',
    );
    if (name == null) return;
    ForumCollectionStore.instance.rename(collection.id, name);
  }

  Future<void> _editIntro(Collection collection) async {
    final intro = await showCollectionNameSheet(
      context,
      title: '改简介',
      initial: collection.intro,
      confirmText: '保存',
      hint: '一句说明（可留空）',
      maxLines: 3,
    );
    if (intro == null) return;
    ForumCollectionStore.instance.setIntro(collection.id, intro);
  }

  Future<void> _newGroup(Collection collection) async {
    final name = await showCollectionNameSheet(
      context,
      title: '新建分组',
      confirmText: '新建',
      hint: '分组名，如「正篇」「番外」',
    );
    if (name == null || name.isEmpty) return;
    ForumCollectionStore.instance.addGroup(collection.id, name);
  }

  Future<void> _deleteCollection(Collection collection) async {
    final ok = await showYmConfirm(
      context,
      title: '删除合集',
      content: '「${collection.name.isEmpty ? '未命名合集' : collection.name}」会从书架移除，'
          '阅读进度将会保留。',
      confirmText: '删除',
      danger: true,
    );
    if (ok != true || !mounted) return;
    ForumCollectionStore.instance.deleteCollection(collection.id);
    Navigator.of(context).maybePop();
  }

  /* ------------------------------ 检查更新 ------------------------------ */

  Future<void> _editUpdateRules(Collection collection) async {
    final edit = await showCollectionUpdateRuleSheet(context, collection);
    if (edit == null || !mounted) return;
    if (edit.remove) {
      // 删掉规则 = 关掉更新能力，「检查更新」随之灰显。`lastCheckedAt` 不连带清。
      ForumCollectionStore.instance
          .setUpdateRules(collection.id, const <UpdateRule>[]);
      return;
    }
    final rule = edit.rule;
    if (rule == null) return;
    ForumCollectionStore.instance
        .setUpdateRules(collection.id, <UpdateRule>[rule]);
  }

  Future<void> _checkUpdate(Collection collection) async {
    if (_checking) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastCheckAt < 60000) {
      showYmToast(context, '刚检查过，稍后再试');
      return;
    }
    _lastCheckAt = now;
    setState(() {
      _checking = true;
      _checkingDone = 0;
      _checkingTotal = collection.updateRules.length;
    });

    final result = await _checker.check(
      collection,
      onProgress: (done, total) {
        if (!mounted) return;
        setState(() {
          _checkingDone = done;
          _checkingTotal = total;
        });
      },
    );
    if (!mounted) return;
    setState(() => _checking = false);

    final error = result.errorCode;
    if (error != null) {
      // 一条候选都没拿到又确实失败过：不写 lastCheckedAt，也不报「已是最新」。
      showYmToast(context, _checkErrorText(error));
      return;
    }

    ForumCollectionStore.instance.markChecked(collection.id);
    if (result.candidates.isEmpty) {
      showYmToast(context, '已是最新');
      return;
    }

    final picked =
        await showCollectionUpdateSheet(context, collection, result);
    if (picked == null || picked.isEmpty || !mounted) return;
    final added = applyUpdateCandidates(collection.id, picked);
    showYmToast(context, added == 0 ? '已在合集中' : '已加入 $added 条');
  }

  String _checkErrorText(String code) {
    switch (code) {
      case 'LOGIN_REQUIRED':
        return '需要登录后才能检查更新';
      case 'WAF':
        return '论坛正在安全验证，稍后再试';
      case 'SEARCH_FORM':
      case 'SEARCH_LOCATION':
        return '搜索暂时不可用，稍后再试';
      default:
        return '网络没能连上，稍后再试';
    }
  }

  /* ------------------------------ 条目菜单 ------------------------------ */

  Future<void> _entryMenu(
    BuildContext rowContext,
    Collection collection,
    CollectionGroup group,
    CollectionEntry entry,
  ) async {
    final index = collection.flatEntries.indexWhere((e) => e.tid == entry.tid) + 1;
    final others = collection.groups.where((g) => g.id != group.id).toList();
    final box = rowContext.findRenderObject();
    final screen = MediaQuery.sizeOf(context);
    var top = screen.height * 0.3;
    if (box is RenderBox && box.attached) {
      final pos = box.localToGlobal(Offset.zero);
      top = pos.dy.clamp(YmMenuMetrics.dotsHit, screen.height * 0.6);
    }
    final summary = CollectionSummary.of(collection);
    final title = summary.displayName(entry);

    await showYmMenu(
      context,
      placement: YmMenuPlacement(
        top: top,
        right: 14,
        origin: YmMenuOrigin.topRight,
      ),
      sections: [
        YmMenuSection(
          label: '$title · 第 ${index.toString().padLeft(2, '0')} 条',
          items: [
            YmMenuItemData(label: '改条目名', onTap: () => _renameEntry(collection, entry, title)),
            YmMenuItemData(
              label: '上移一位',
              enabled: _canNudge(collection, entry, -1),
              onTap: () => ForumCollectionStore.instance.nudgeEntry(
                collection.id,
                entry.tid,
                -1,
              ),
            ),
            YmMenuItemData(
              label: '下移一位',
              enabled: _canNudge(collection, entry, 1),
              onTap: () => ForumCollectionStore.instance.nudgeEntry(
                collection.id,
                entry.tid,
                1,
              ),
            ),
            for (final g in others)
              YmMenuItemData(
                label: '移动到「${g.name.isEmpty ? '未分组' : g.name}」末尾',
                onTap: () => ForumCollectionStore.instance.moveEntry(
                  collectionId: collection.id,
                  tid: entry.tid,
                  toGroupId: g.id,
                ),
              ),
            if (summary.stateOf(entry.tid) == CollectionEntryState.invalid)
              YmMenuItemData(
                label: '重试打开',
                description: '再打一次这个帖子，能打开就恢复正常',
                onTap: () => _retry(collection, entry.tid),
              ),
          ],
          separatorAfter: true,
        ),
        YmMenuSection(
          items: [
            YmMenuItemData(
              label: '从合集移除',
              danger: true,
              onTap: () => _removeEntry(collection, entry, title),
            ),
          ],
        ),
      ],
      semanticLabel: '条目操作',
    );
  }

  bool _canNudge(Collection collection, CollectionEntry entry, int delta) {
    for (final g in collection.groups) {
      final index = g.entries.indexWhere((e) => e.tid == entry.tid);
      if (index < 0) continue;
      final next = index + delta;
      return next >= 0 && next < g.entries.length;
    }
    return false;
  }

  Future<void> _renameEntry(
    Collection collection,
    CollectionEntry entry,
    String current,
  ) async {
    final name = await showCollectionNameSheet(
      context,
      title: '改条目名',
      initial: entry.title.isEmpty ? current : entry.title,
      confirmText: '保存',
      hint: '条目名',
    );
    if (name == null) return;
    ForumCollectionStore.instance.renameEntry(collection.id, entry.tid, name);
  }

  Future<void> _removeEntry(
    Collection collection,
    CollectionEntry entry,
    String title,
  ) async {
    final ok = await showYmConfirm(
      context,
      title: '从合集移除',
      content: '「$title」会从这个合集里移除，原帖与阅读进度不受影响。',
      confirmText: '移除',
      danger: true,
    );
    if (ok != true) return;
    ForumCollectionStore.instance.removeEntry(collection.id, entry.tid);
  }

  /* ------------------------------ 组菜单 ------------------------------ */

  Future<void> _groupMenu(
    BuildContext rowContext,
    Collection collection,
    CollectionGroup group,
  ) async {
    final box = rowContext.findRenderObject();
    final screen = MediaQuery.sizeOf(context);
    var top = screen.height * 0.3;
    if (box is RenderBox && box.attached) {
      final pos = box.localToGlobal(Offset.zero);
      top = pos.dy.clamp(YmMenuMetrics.dotsHit, screen.height * 0.6);
    }
    await showYmMenu(
      context,
      placement: YmMenuPlacement(top: top, right: 14, origin: YmMenuOrigin.topRight),
      sections: [
        YmMenuSection(
          items: [
            YmMenuItemData(
              label: '改组名',
              onTap: () => _renameGroup(collection, group),
            ),
          ],
          separatorAfter: true,
        ),
        YmMenuSection(
          items: [
            YmMenuItemData(
              label: '删除分组',
              description: '会连组内 ${group.entries.length} 条一起删',
              danger: true,
              onTap: () => _deleteGroup(collection, group),
            ),
          ],
        ),
      ],
      semanticLabel: '分组操作',
    );
  }

  Future<void> _renameGroup(Collection collection, CollectionGroup group) async {
    final name = await showCollectionNameSheet(
      context,
      title: '改组名',
      initial: group.name,
      confirmText: '保存',
      hint: '分组名',
    );
    if (name == null) return;
    ForumCollectionStore.instance.renameGroup(collection.id, group.id, name);
  }

  Future<void> _deleteGroup(Collection collection, CollectionGroup group) async {
    final count = group.entries.length;
    final ok = await showYmConfirm(
      context,
      title: '删除分组',
      content: count == 0
          ? '「${group.name.isEmpty ? '未分组' : group.name}」是空分组，删除不影响任何条目。'
          : '「${group.name.isEmpty ? '未分组' : group.name}」里的 $count 条会一起删掉，'
              '原帖与阅读进度不受影响。',
      confirmText: '删除',
      danger: true,
    );
    if (ok != true) return;
    ForumCollectionStore.instance.deleteGroup(collection.id, group.id);
  }

  /* ------------------------------ 选择模式 ------------------------------ */

  void _toggleSelect(String tid) {
    setState(() {
      if (!_selected.remove(tid)) _selected.add(tid);
      if (_selected.isEmpty) _selecting = false;
    });
  }

  void _selectAll(List<CollectionEntry> entries) {
    setState(() {
      if (_selected.length == entries.length) {
        _selected.clear();
        _selecting = false;
      } else {
        _selected
          ..clear()
          ..addAll(entries.map((e) => e.tid));
      }
    });
  }

  Future<void> _removeSelected(Collection collection) async {
    if (_selected.isEmpty) return;
    final ok = await showYmConfirm(
      context,
      title: '移出合集',
      content: '把选中的 ${_selected.length} 条移出这个合集？原帖与阅读进度不受影响。',
      confirmText: '移出',
      danger: true,
    );
    if (ok != true || !mounted) return;
    ForumCollectionStore.instance.removeEntries(collection.id, _selected);
    setState(() {
      _selected.clear();
      _selecting = false;
    });
  }

  /* ------------------------------ 失效重试 ------------------------------ */

  Future<void> _retry(Collection collection, String tid) async {
    if (_retrying.contains(tid)) return;
    setState(() => _retrying.add(tid));
    final result = await probeCollectionTid(tid);
    if (!mounted) return;
    setState(() => _retrying.remove(tid));
    switch (result.status) {
      case CollectionProbeStatus.valid:
        ForumCollectionStore.instance.setInvalid(collection.id, tid, false);
        if (result.title.isNotEmpty) {
          ForumCollectionStore.instance.renameEntry(collection.id, tid, result.title);
        }
        showYmToast(context, '这条能打开了');
      case CollectionProbeStatus.invalid:
        showYmToast(context, result.message.isEmpty ? '还是打不开' : result.message);
      case CollectionProbeStatus.unknown:
        showYmToast(context, '网络没能连上，稍后再试');
    }
  }

  /* ------------------------------ 渲染 ------------------------------ */

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: AnimatedBuilder(
        animation: Listenable.merge([
          ForumCollectionStore.instance,
          ForumTrackStore.instance,
        ]),
        builder: (context, _) {
          final collection = _collection;
          if (collection == null) {
            return Column(
              children: [
                YmTopBar(leading: const YmBackButton(), title: '合集'),
                Expanded(
                  child: ListView(
                    children: const [YmStateView(title: '这个合集已经不在了')],
                  ),
                ),
              ],
            );
          }
          final summary = CollectionSummary.of(collection);
          return Column(
            children: [
              YmTopBar(
                leading: const YmBackButton(),
                title: collection.name.isEmpty ? '未命名合集' : collection.name,
                subtitle: summary.subtitle,
                trailing: _selecting
                    ? YmTopBarAction(
                        label: '取消',
                        onTap: () => setState(() {
                          _selecting = false;
                          _selected.clear();
                        }),
                      )
                    : _checking
                        // 检查期间 ⋯ 换成只读进度，点不动。
                        ? YmTopBarAction(
                            label: '检查中 '
                                '${_checkingDone < 1 ? 1 : _checkingDone}'
                                '/$_checkingTotal',
                            enabled: false,
                          )
                        : YmMenuIconTrigger(
                            key: _menuKey,
                            isOpen: _menuOpen,
                            onTap: _openMenu,
                          ),
              ),
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    collection.entryCount == 0
                        ? ListView(
                            children: const [
                              YmStateView(
                                title: '这个合集还没有条目',
                                desc: '在帖子页点「加入合集」，添加第一条内容。',
                              ),
                            ],
                          )
                        : _body(collection, summary),
                    if (_selecting)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: YmSelectBar(
                          countText: '已选 ${_selected.length} 项',
                          leading: YmSelectAction(
                            label: _selected.length == collection.entryCount
                                ? '取消全选'
                                : '全选',
                            kind: YmSelectActionKind.selectAll,
                            onTap: () => _selectAll(collection.flatEntries),
                          ),
                          trailing: YmSelectAction(
                            label: '移出',
                            kind: YmSelectActionKind.delete,
                            enabled: _selected.isNotEmpty,
                            onTap: () => _removeSelected(collection),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _body(Collection collection, CollectionSummary summary) {
    final c = YmScope.of(context).colors;
    // 渲染前先过排序策略：本期是 manual（保序），换成按话序时只改这一行，
    // 序号跟着 view 的数组顺序走。
    final view = const ManualCollectionOrder().apply(collection);
    final flat = view.flatEntries;
    final blocks = <Widget>[];

    // 列表头三块：类型（只读小片）/ 简介 / 上次检查。空的一律不画占位。
    final kind = view.kind.trim();
    final meta = <Widget>[
      if (kind.isNotEmpty)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: c.brandTint,
            borderRadius: BorderRadius.circular(YmRadius.pill),
          ),
          child: Text(
            kind,
            style: TextStyle(
              fontSize: YmFont.micro11,
              fontWeight: FontWeight.w700,
              color: c.brandInk,
            ),
          ),
        ),
      if (view.intro.isNotEmpty)
        Text(
          view.intro,
          style: TextStyle(
            fontSize: YmFont.small12,
            height: 1.65,
            color: c.text2,
          ),
        ),
      if (view.lastCheckedAt > 0)
        Text(
          '上次检查：'
          '${ymRecentTimeText(view.lastCheckedAt, labelToday: true)}',
          style: TextStyle(fontSize: YmFont.micro11, height: 1.6, color: c.text3),
        ),
    ];

    var first = true;
    for (final group in view.groups) {
      final collapsed = view.isCollapsed(group.id);
      // 组与组之间 14；顶栏到首块也由列表的 14 顶距承担。
      if (!first) blocks.add(const SizedBox(height: 14));
      first = false;
      // 组头在卡片**外**：标题不属于卡片内容，卡片只装条目。
      if (!group.isUnnamed) {
        blocks.add(
          Builder(
            builder: (rowCtx) => YmCollectionGroupRow(
              name: group.name,
              count: group.entries.length,
              collapsed: collapsed,
              onTap: () => ForumCollectionStore.instance.toggleGroupCollapsed(
                view.id,
                group.id,
              ),
              onEditor: () => _groupMenu(rowCtx, view, group),
            ),
          ),
        );
      }
      if (collapsed || group.entries.isEmpty) continue;

      blocks.add(
        YmCardList(
          children: [
            for (final entry in group.entries)
              Builder(
                builder: (rowCtx) {
                  final index = flat.indexWhere((e) => e.tid == entry.tid) + 1;
                  final state = summary.stateOf(entry.tid);
                  return YmCollectionEntryRow(
                    index: index,
                    title: summary.displayName(entry),
                    state: state,
                    stateText: _retrying.contains(entry.tid)
                        ? '正在重试…'
                        : summary.stateText(entry.tid),
                    selectionMode: _selecting,
                    selected: _selected.contains(entry.tid),
                    onTap: () {
                      if (_selecting) {
                        _toggleSelect(entry.tid);
                        return;
                      }
                      ymPush(context, ForumThreadPage(tid: entry.tid));
                    },
                    onLongPress: () => _selecting
                        ? _toggleSelect(entry.tid)
                        : _entryMenu(rowCtx, view, group, entry),
                    onRemove: state == CollectionEntryState.invalid && !_selecting
                        ? () => _removeEntry(
                              view,
                              entry,
                              summary.displayName(entry),
                            )
                        : null,
                  );
                },
              ),
          ],
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.only(top: 14, bottom: 10),
      children: [
        if (meta.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < meta.length; i++) ...[
                  if (i > 0) const SizedBox(height: 6),
                  meta[i],
                ],
              ],
            ),
          ),
        ...blocks,
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
          child: Text(
            '长按条目：改名、调整顺序、移动到其他分组。',
            style: TextStyle(fontSize: YmFont.micro11, height: 1.6, color: c.text3),
          ),
        ),
      ],
    );
  }
}