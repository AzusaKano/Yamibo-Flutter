// 合集界面回归（不联网）：入口随开关出现 / 列表副行 / 内页组头折叠与条目状态。
// 只断言协议与状态，不碰任何观感数值。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_flutter/data/app_state.dart';
import 'package:yamibo_flutter/data/collection_prefs.dart';
import 'package:yamibo_flutter/data/forum/forum_collection.dart';
import 'package:yamibo_flutter/data/forum/forum_track.dart';
import 'package:yamibo_flutter/design/theme.dart';
import 'package:yamibo_flutter/design/widgets/menu.dart';
import 'package:yamibo_flutter/pages/forum/forum_collection_edit_page.dart';
import 'package:yamibo_flutter/pages/forum/forum_collection_page.dart';
import 'package:yamibo_flutter/pages/shelf_page.dart';

void main() {
  setUp(() {
    rootTab.value = 0;
    ForumCollectionStore.resetForTest();
    ForumTrackStore.resetForTest();
    YmCollectionPrefs.resetForTest();
  });

  tearDown(() {
    ForumCollectionStore.resetForTest();
    ForumTrackStore.resetForTest();
    YmCollectionPrefs.resetForTest();
  });

  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final colors = ymPalette(YmThemeId.yamibo, Brightness.light);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildYmTheme(colors, Brightness.light),
        builder: (context, child) => YmScope(
          colors: colors,
          themeId: YmThemeId.yamibo,
          onThemeChanged: (_) {},
          child: child ?? const SizedBox.shrink(),
        ),
        // 书架页在真机上挂在 Scaffold 的 body 里，页面自己不是 Scaffold；
        // 搜索态的输入框也需要 Material 祖先。
        home: Scaffold(body: page),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 用例收尾：掐掉防抖计时器（FakeAsync 下留着会被判「Timer 仍在排队」）。
  Future<void> drain(WidgetTester tester) async {
    ForumCollectionStore.resetForTest();
    ForumTrackStore.resetForTest();
    YmCollectionPrefs.resetForTest();
    await tester.pump();
  }

  testWidgets('开关关：书架只有三枚胶囊；打开后出现「合集」；关掉数据仍在', (tester) async {
    await pumpPage(tester, const ShelfPage());
    expect(find.text('本地'), findsOneWidget);
    expect(find.text('在线（书签）'), findsOneWidget);
    expect(find.text('追帖'), findsOneWidget);
    expect(find.text('合集'), findsNothing);

    YmCollectionPrefs.instance.setEnabled(true);
    await tester.pumpAndSettle();
    expect(find.text('合集'), findsOneWidget);

    // 关掉入口但数据不删
    ForumCollectionStore.instance.createCollection(name: '甲');
    YmCollectionPrefs.instance.setEnabled(false);
    await tester.pumpAndSettle();
    expect(find.text('合集'), findsNothing);
    expect(ForumCollectionStore.instance.collections.length, 1);

    YmCollectionPrefs.instance.setEnabled(true);
    await tester.pumpAndSettle();
    expect(find.text('合集'), findsOneWidget);
    expect(ForumCollectionStore.instance.collections.length, 1);
    await drain(tester);
  });

  testWidgets('合集列表：新建合集后出现一行，副行是「空合集」', (tester) async {
    YmCollectionPrefs.instance.setEnabled(true);
    ForumCollectionStore.instance.createCollection(name: '若能成为你');
    await pumpPage(tester, const ShelfPage());

    await tester.tap(find.text('合集'));
    await tester.pumpAndSettle();

    expect(find.text('若能成为你'), findsOneWidget);
    expect(find.text('空合集'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('内页：组头可折叠，折叠后条目消失、组头保留', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    final g = store.addGroup(c.id, '正篇')!;
    store.addEntry(collectionId: c.id, tid: '11', title: '第1话', groupId: g);
    store.addEntry(collectionId: c.id, tid: '12', title: '第2话', groupId: g);

    await pumpPage(tester, ForumCollectionPage(collectionId: c.id));
    expect(find.text('第1话'), findsOneWidget);
    expect(find.text('第2话'), findsOneWidget);

    await tester.tap(find.text('正篇'));
    await tester.pumpAndSettle();
    expect(find.text('第1话'), findsNothing);
    expect(find.text('正篇'), findsOneWidget);
    expect(store.byId(c.id)!.isCollapsed(g), isTrue);

    await tester.tap(find.text('正篇'));
    await tester.pumpAndSettle();
    expect(find.text('第1话'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('条目状态读追帖进度：已读完 / 读到 60% / 未读', (tester) async {
    final store = ForumCollectionStore.instance;
    final tracks = ForumTrackStore.instance;
    final c = store.createCollection(name: '甲');
    store.addEntry(collectionId: c.id, tid: '11', title: '第1话');
    store.addEntry(collectionId: c.id, tid: '12', title: '第2话');
    store.addEntry(collectionId: c.id, tid: '13', title: '第3话');

    tracks.recordReaderProgress(
      tid: '11',
      tocPid: 'p1',
      tocIndex: 0,
      tocTitle: '',
      percent: 1.0,
    );
    tracks.recordReaderProgress(
      tid: '12',
      tocPid: 'p2',
      tocIndex: 1,
      tocTitle: '',
      percent: 0.6,
    );

    await pumpPage(tester, ForumCollectionPage(collectionId: c.id));
    expect(find.text('已读完'), findsOneWidget);
    expect(find.text('读到 60%'), findsOneWidget);
    expect(find.text('未读'), findsOneWidget);
    // 顶栏副行：读到的是最后读的那条（12）
    expect(find.text('共 3 条 · 读到 第2话'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('空合集进内页是空态', (tester) async {
    final c = ForumCollectionStore.instance.createCollection(name: '甲');
    await pumpPage(tester, ForumCollectionPage(collectionId: c.id));
    expect(find.text('这个合集还没有条目'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('只读过楼层的条目显示「已读」，不写「未读」', (tester) async {
    final store = ForumCollectionStore.instance;
    final tracks = ForumTrackStore.instance;
    final c = store.createCollection(name: '甲');
    store.addEntry(collectionId: c.id, tid: '21', title: '普通帖');
    // 普通帖子页写的是楼层进度，readerPercent 一直是 0
    tracks.recordRead(tid: '21', pid: 'p9', floor: 128, page: 7, totalPages: 12);

    await pumpPage(tester, ForumCollectionPage(collectionId: c.id));
    expect(find.text('已读'), findsOneWidget);
    expect(find.text('未读'), findsNothing);
    await drain(tester);
  });

  testWidgets('合集 tab 的搜索按合集名与简介筛，副行报「找到 N 个」', (tester) async {
    YmCollectionPrefs.instance.setEnabled(true);
    final store = ForumCollectionStore.instance;
    store.createCollection(name: '若能成为你');
    store.createCollection(name: '短篇集 · ろここ');

    await pumpPage(tester, const ShelfPage());
    await tester.tap(find.text('合集'));
    await tester.pumpAndSettle();
    expect(find.text('短篇集 · ろここ'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '若能');
    await tester.pumpAndSettle();

    expect(find.text('若能成为你'), findsOneWidget);
    expect(find.text('短篇集 · ろここ'), findsNothing);
    expect(find.text('找到 1 个'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('失效条目：灰显标签 + 「移除」，不静默消失', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    store.addEntry(collectionId: c.id, tid: '11', title: '第1话');
    store.addEntry(collectionId: c.id, tid: '12', title: '第2话');
    store.replaceInvalid(c.id, <String>{'12'});

    await pumpPage(tester, ForumCollectionPage(collectionId: c.id));
    expect(find.text('失效'), findsOneWidget);
    expect(find.text('移除'), findsOneWidget);
    expect(find.text('第2话'), findsOneWidget);
    expect(find.text('共 2 条 · 还没开始读 · 1 条失效'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('批量编辑：改名后点保存才写回 store', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    final g = store.byId(c.id)!.groups.first.id;
    store.addEntry(collectionId: c.id, tid: '11', title: '旧名', groupId: g);

    await pumpPage(tester, ForumCollectionEditPage(collectionId: c.id));
    // 组名与条目名各一个输入框，条目那个在后面
    await tester.enterText(find.byType(TextField).last, '第1话');
    await tester.pumpAndSettle();

    // 未保存时 store 不能变
    expect(store.byId(c.id)!.flatEntries.single.title, '旧名');

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(store.byId(c.id)!.flatEntries.single.title, '第1话');
    await drain(tester);
  });

  testWidgets('批量编辑：组头圆圈全选整组，出现「已选 N 条」', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    final g = store.byId(c.id)!.groups.first.id;
    store.addEntry(collectionId: c.id, tid: '11', title: '第1话', groupId: g);
    store.addEntry(collectionId: c.id, tid: '12', title: '第2话', groupId: g);

    await pumpPage(tester, ForumCollectionEditPage(collectionId: c.id));
    await tester.tap(find.bySemanticsLabel('全选分组「未分组」'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 条'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('内页：选择条目后底部条出现，移出仅动结构', (tester) async {
    final store = ForumCollectionStore.instance;
    final tracks = ForumTrackStore.instance;
    final c = store.createCollection(name: '甲');
    store.addEntry(collectionId: c.id, tid: '11', title: '第1话');
    store.addEntry(collectionId: c.id, tid: '12', title: '第2话');
    tracks.track(tid: '11', title: '帖子甲');

    await pumpPage(tester, ForumCollectionPage(collectionId: c.id));
    // 打开 ⋯ 菜单进选择模式
    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择条目'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('第1话'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 项'), findsOneWidget);

    await tester.tap(find.text('移出'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移出').last);
    await tester.pumpAndSettle();

    expect(
      store.byId(c.id)!.flatEntries.map((e) => e.tid),
      <String>['12'],
    );
    expect(tracks.isTracked('11'), isTrue);
    await drain(tester);
  });
}
