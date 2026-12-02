// 合集界面回归（不联网）：入口随开关出现 / 列表副行 / 内页组头折叠与条目状态。
// 只断言协议与状态，不碰任何观感数值。
import 'dart:async' show Completer;
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_flutter/data/app_state.dart';
import 'package:yamibo_flutter/data/forum/forum_http.dart';
import 'package:yamibo_flutter/data/forum/forum_collection.dart';
import 'package:yamibo_flutter/data/forum/forum_collection_cover.dart';
import 'package:yamibo_flutter/data/forum/forum_collection_update.dart';
import 'package:yamibo_flutter/data/forum/forum_external_source.dart';
import 'package:yamibo_flutter/data/forum/forum_track.dart';
import 'package:yamibo_flutter/design/theme.dart';
import 'package:yamibo_flutter/design/widgets/menu.dart';
import 'package:yamibo_flutter/design/widgets/button.dart' show YmDialogButton;
import 'package:yamibo_flutter/design/widgets/chip.dart' show YmChip;
import 'package:yamibo_flutter/design/widgets/nav_icon.dart';
import 'package:yamibo_flutter/design/widgets/top_bar.dart';
import 'package:yamibo_flutter/pages/forum/forum_collection_edit_page.dart';
import 'package:yamibo_flutter/pages/forum/forum_collection_info_page.dart';
import 'package:yamibo_flutter/pages/forum/forum_collection_update_rules_page.dart';
import 'package:yamibo_flutter/pages/forum/forum_collection_sheets.dart';
import 'package:yamibo_flutter/pages/forum/forum_collection_page.dart';
import 'package:yamibo_flutter/pages/forum/forum_thread_page.dart';
import 'package:yamibo_flutter/pages/routes.dart' show ymPush;
import 'package:yamibo_flutter/pages/shelf_page.dart';

void main() {
  setUpAll(() {
    // 内页进页面会顺手抓一次封面；测试里把站点通道拦掉，空页即「没有首图」，
    // 不走真网络（真网络会留 pending timer）。
    ForumHttp.debugHandler = (url) async =>
        ForumRawResponse(status: 200, body: '');
  });

  tearDownAll(() => ForumHttp.debugHandler = null);

  setUp(() {
    rootTab.value = 0;
    ForumCollectionStore.resetForTest();
    ForumTrackStore.resetForTest();
  });

  tearDown(() {
    ForumCollectionStore.resetForTest();
    ForumTrackStore.resetForTest();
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
    await tester.pump();
  }

  testWidgets('书架四枚胶囊常驻，「合集」不再随开关出现', (tester) async {
    await pumpPage(tester, const ShelfPage());
    expect(find.text('本地'), findsOneWidget);
    expect(find.text('在线（书签）'), findsOneWidget);
    expect(find.text('追帖'), findsOneWidget);
    expect(find.text('合集'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('合集列表：新建合集后出现一行，副行是「空合集」', (tester) async {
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

  testWidgets('条目状态读追帖进度：已看完 / 读到 60% / 未读', (tester) async {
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
    expect(find.text('已看完'), findsOneWidget);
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

  testWidgets('只读过楼层的条目显示「读到 N 楼」，不写「未读」', (tester) async {
    final store = ForumCollectionStore.instance;
    final tracks = ForumTrackStore.instance;
    final c = store.createCollection(name: '甲');
    store.addEntry(collectionId: c.id, tid: '21', title: '普通帖');
    // 普通帖子页写的是楼层进度，readerPercent 一直是 0
    tracks.recordRead(tid: '21', pid: 'p9', floor: 128, page: 7, totalPages: 12);

    await pumpPage(tester, ForumCollectionPage(collectionId: c.id));
    expect(find.text('读到 128 楼'), findsOneWidget);
    expect(find.text('已读'), findsNothing);
    expect(find.text('未读'), findsNothing);
    await drain(tester);
  });

  testWidgets('合集 tab 的搜索按合集名与简介筛，副行报「找到 N 个」', (tester) async {
    final store = ForumCollectionStore.instance;
    store.createCollection(name: '若能成为你');
    store.createCollection(name: '短篇集 · ろここ');

    await pumpPage(tester, const ShelfPage());
    await tester.tap(find.text('合集'));
    await tester.pumpAndSettle();
    expect(find.text('短篇集 · ろここ'), findsOneWidget);

    await tester.tap(find.byWidgetPredicate((w) => w is YmNavIcon && w.name == 'search'));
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

  testWidgets('批量编辑：递增 / 递减两行，递减只反有数字的、沉底不动', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    final g = store.byId(c.id)!.groups.first.id;
    store.addEntry(collectionId: c.id, tid: '1', title: '第1话', groupId: g);
    store.addEntry(collectionId: c.id, tid: '3', title: '第3话', groupId: g);
    store.addEntry(collectionId: c.id, tid: 'x', title: '番外', groupId: g);

    await pumpPage(tester, ForumCollectionEditPage(collectionId: c.id));
    await tester.tap(find.bySemanticsLabel('全选分组「未分组」'));
    await tester.pumpAndSettle();
    expect(find.text('已选 3 条'), findsOneWidget);

    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    expect(find.text('按序号排序 · 递增'), findsOneWidget);
    expect(find.text('按序号排序 · 递减'), findsOneWidget);

    await tester.tap(find.text('按序号排序 · 递减'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(
      store.byId(c.id)!.flatEntries.map((e) => e.tid),
      <String>['3', '1', 'x'],
    );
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

  testWidgets('封面缩图：宽度按 92 缩、编码成 PNG，解码后尺寸对得上', (tester) async {
    // 图片解码走的是真实异步（引擎回调），必须放在 runAsync 里，否则永远不完成。
    await tester.runAsync(() async {
      // 用原始像素造一张 400×600 的图，不用 PictureRecorder（测试环境没有光栅表面）。
      const width = 400;
      const height = 600;
      final pixels = Uint8List(width * height * 4);
      for (var i = 0; i < pixels.length; i += 4) {
        pixels[i] = 0x88;
        pixels[i + 1] = 0x44;
        pixels[i + 2] = 0x22;
        pixels[i + 3] = 0xFF;
      }
      final completer = Completer<ui.Image>();
      ui.decodeImageFromPixels(
        pixels,
        width,
        height,
        ui.PixelFormat.rgba8888,
        completer.complete,
      );
      final image = await completer.future;
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();

      final shrunk = await ymShrinkCover(data!.buffer.asUint8List());
      expect(shrunk, isNotNull);
      final size = await ymCoverSizeOf(shrunk!);
      expect(size, isNotNull);
      expect(size!.$1, kCollectionCoverWidth);
      expect(size.$2, 138); // 400×600 等比缩到宽 92
    });
  });

  testWidgets('批量重命名：不重编号时，开始数字 / 方向 / 位置 三处灰显', (tester) async {
    await pumpPage(
      tester,
      Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: TextButton(
              onPressed: () => showCollectionRenameSheet(
                ctx,
                samples: const <String>['第7话', '第8话'],
                count: 2,
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    YmChip chip(String label) =>
        tester.widget<YmChip>(find.widgetWithText(YmChip, label));
    YmSheetInput startInput() => tester.widget<YmSheetInput>(
          find.byWidgetPredicate(
            (w) => w is YmSheetInput && w.hint == '1',
          ),
        );

    // 初始：匹配为空 = 整名替换，序号参与
    expect(startInput().enabled, isTrue);
    expect(chip('递增').enabled, isTrue);

    // 去掉【】前缀：只治名字、不编号 → 开始数字与方向全灰
    // （预设条是横滑的，这一枚在可视区外，先滚进来再点）
    await tester.ensureVisible(find.text('去掉【】前缀'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('去掉【】前缀'));
    await tester.pumpAndSettle();
    expect(startInput().enabled, isFalse);
    expect(chip('递增').enabled, isFalse);
    expect(chip('递减').enabled, isFalse);

    // 正则 + 捕获组、替换里没有 {n}：仍然不编号
    await tester.enterText(
      find.byWidgetPredicate((w) => w is YmSheetInput && w.hint.contains('正则')),
      r'第(\d+)话',
    );
    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is YmSheetInput && w.hint.contains('捕获组'),
      ),
      r'第$1章',
    );
    await tester.pumpAndSettle();
    expect(startInput().enabled, isFalse);
    expect(chip('递增').enabled, isFalse);
    expect(find.text('第7话 → 第7章'), findsOneWidget);

    // 替换里写上 {n}：序号重新参与，开始数字与方向可用
    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is YmSheetInput && w.hint.contains('捕获组'),
      ),
      r'第{n}章',
    );
    await tester.pumpAndSettle();
    expect(startInput().enabled, isTrue);
    expect(chip('递增').enabled, isTrue);
    await drain(tester);
  });

  testWidgets('批量重命名弹层：点预设后预览跟着变', (tester) async {
    await pumpPage(
      tester,
      Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: TextButton(
              onPressed: () => showCollectionRenameSheet(
                ctx,
                samples: const <String>['第7话', '第8话', '第9话', '第10话'],
                count: 4,
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('批量重命名'), findsOneWidget);
    expect(find.text('第N话'), findsOneWidget);

    // 修剪预设：只留第N话，话号原值不动（不重编号）
    await tester.ensureVisible(find.text('只留第N话'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('只留第N话'));
    await tester.pumpAndSettle();
    expect(find.text('第7话 → 第7话'), findsOneWidget);

    // 加缀预设：原名不动，前面补号（预设条横滑，后面的先滚进来）
    await tester.ensureVisible(find.text('前面加序号'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('前面加序号'));
    await tester.pumpAndSettle();
    expect(find.text('第7话 → 1第7话'), findsOneWidget);

    // 换成纯编号：整名变成序号
    await tester.ensureVisible(find.text('纯编号'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('纯编号'));
    await tester.pumpAndSettle();
    expect(find.text('第7话 → 1'), findsOneWidget);

    // 转递减：号码范围不变，第一条拿 4（共 4 条）
    await tester.tap(find.text('递减'));
    await tester.pumpAndSettle();
    expect(find.text('第7话 → 4'), findsOneWidget);
    await tester.tap(find.text('递增'));
    await tester.pumpAndSettle();
    expect(find.text('第7话 → 1'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('批量重命名：递减把最大号给列表第一条', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    final g = store.byId(c.id)!.groups.first.id;
    store.addEntry(collectionId: c.id, tid: '1', title: '第1话', groupId: g);
    store.addEntry(collectionId: c.id, tid: '2', title: '第2话', groupId: g);
    store.addEntry(collectionId: c.id, tid: '3', title: '第3话', groupId: g);

    await pumpPage(tester, ForumCollectionEditPage(collectionId: c.id));
    await tester.tap(find.bySemanticsLabel('全选分组「未分组」'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    await tester.tap(find.text('批量重命名'));
    await tester.pumpAndSettle();

    // 预设条横滑，覆盖型排在最右，先滚进来
    await tester.ensureVisible(find.text('第N话'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第N话'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('递减'));
    await tester.pumpAndSettle();
    expect(find.text('第1话 → 第3话'), findsOneWidget);

    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(
      store.byId(c.id)!.flatEntries.map((e) => e.title),
      <String>['第3话', '第2话', '第1话'],
    );
    await drain(tester);
  });

  testWidgets('导入面板：有「从文件选择」，通道缺失时留在面板不走', (tester) async {
    await pumpPage(
      tester,
      Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: TextButton(
              onPressed: () => showCollectionImportSheet(ctx),
              child: const Text('打开导入'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开导入'));
    await tester.pumpAndSettle();
    expect(find.text('从文件选择'), findsOneWidget);
    // 标题与底部确认钮都是「导入」
    expect(find.text('导入'), findsNWidgets(2));

    // 测试环境没有原生通道：选文件返回 null，面板不该关。
    await tester.tap(find.text('从文件选择'));
    await tester.pumpAndSettle();
    expect(find.text('导入'), findsNWidgets(2));
    await drain(tester);
  });

  /* ------------------------------ 修改信息 ------------------------------ */

  testWidgets('菜单：「改合集名」「改简介」合并成一行「修改信息」', (tester) async {
    final c = ForumCollectionStore.instance.createCollection(name: '甲');
    await pumpPage(tester, ForumCollectionPage(collectionId: c.id));

    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    expect(find.text('修改信息'), findsOneWidget);
    expect(find.text('改合集名'), findsNothing);
    expect(find.text('改简介'), findsNothing);
    await drain(tester);
  });

  /// 当前页保存后会 `pop`，所以修改信息页要走一次真实推入，不能挂在根路由上。
  Future<void> pumpInfoPage(WidgetTester tester, String collectionId) async {
    await pumpPage(
      tester,
      Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: TextButton(
              onPressed: () => ymPush(
                ctx,
                ForumCollectionInfoPage(collectionId: collectionId),
              ),
              child: const Text('打开修改信息'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开修改信息'));
    await tester.pumpAndSettle();
  }

  testWidgets('修改信息页：名称 / 简介 / 类型一次保存', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '旧名');
    await pumpInfoPage(tester, c.id);

    await tester.enterText(find.byType(TextField).at(0), '新名');
    await tester.enterText(find.byType(TextField).at(1), '一句说明');
    await tester.tap(find.text('漫画'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final after = store.byId(c.id)!;
    expect(after.name, '新名');
    expect(after.intro, '一句说明');
    expect(after.kind, '漫画');
    expect(find.text('打开修改信息'), findsOneWidget, reason: '保存后回到上一页');
    await drain(tester);
  });

  testWidgets('修改信息页：新条目位置写入，放弃修改也不落', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    await pumpInfoPage(tester, c.id);

    expect(find.text('新条目位置'), findsOneWidget);
    expect(find.text('分组末尾'), findsOneWidget);
    expect(find.text('分组最前'), findsOneWidget);

    await tester.tap(find.text('分组最前'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(store.byId(c.id)!.newEntryAtFront, isTrue);

    // 再进：改回末尾但放弃，store 不变
    await tester.tap(find.text('打开修改信息'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分组末尾'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(YmBackButton));
    await tester.pumpAndSettle();
    expect(find.textContaining('新条目位置都不会保存'), findsOneWidget);
    await tester.tap(find.text('放弃'));
    await tester.pumpAndSettle();
    expect(store.byId(c.id)!.newEntryAtFront, isTrue);
    await drain(tester);
  });

  testWidgets('类型：点「自定义」才出输入框，未知值原样保留并能再编辑', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    await pumpInfoPage(tester, c.id);

    // 名称 + 简介两个输入框；自定义没点开就没有第三个
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.tap(find.text('自定义'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(3));

    await tester.enterText(find.byType(TextField).last, '广播剧');
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(store.byId(c.id)!.kind, '广播剧', reason: '不在预设里的值原样存');

    // 再进来：自定义是展开的，输入框里是上次写的值
    await pumpInfoPage(tester, c.id);
    expect(find.byType(TextField), findsNWidgets(3));
    expect(find.text('广播剧'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('类型：预设点第二次取消；有改动返回先问「放弃修改」', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    store.setKind(c.id, '小说');
    await pumpInfoPage(tester, c.id);

    // 再点一次同一条预设 = 取消
    await tester.tap(find.text('小说'));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(YmBackButton));
    await tester.pumpAndSettle();
    expect(find.text('放弃修改'), findsOneWidget);
    await tester.tap(find.text('放弃'));
    await tester.pumpAndSettle();

    expect(store.byId(c.id)!.kind, '小说', reason: '放弃之后不写回');
    expect(find.text('打开修改信息'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('定高输入框：系统字号拉到 3 倍，盒子仍是 46 高', (tester) async {
    final controller = TextEditingController(text: '若能成为你');
    await pumpPage(
      tester,
      MediaQuery(
        data: const MediaQueryData(
          size: Size(360, 800),
          textScaler: TextScaler.linear(3),
        ),
        child: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(14),
              // 与弹层里的用法一致：竖排里由内容定高，不是被父级拉满。
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  YmSheetInput(
                    controller: controller,
                    hint: '合集名',
                    autofocus: false,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    expect(tester.getSize(find.byType(YmSheetInput)).height, 46);
    await drain(tester);
  });

  /* ------------------------------ 检查更新 ------------------------------ */

  testWidgets('菜单两行常驻：无规则时「检查更新」灰显，点了不发请求', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '若能成为你');
    final checker = _CountingChecker();
    await pumpPage(
      tester,
      ForumCollectionPage(collectionId: c.id, updateChecker: checker),
    );

    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    expect(find.text('检查更新'), findsOneWidget);
    expect(find.text('设置更新规则'), findsOneWidget);
    expect(find.text('先设置更新规则'), findsOneWidget);

    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(checker.calls, 0, reason: '没有规则就不该发请求');
    await drain(tester);
  });

  /// 规则页保存后会 pop，走一次真实推入。
  Future<void> pumpRulesPage(WidgetTester tester, String collectionId) async {
    await pumpPage(
      tester,
      Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: TextButton(
              onPressed: () => ymPush(
                ctx,
                ForumCollectionUpdateRulesPage(collectionId: collectionId),
              ),
              child: const Text('打开更新规则'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开更新规则'));
    await tester.pumpAndSettle();
  }

  testWidgets('更新规则页：说明两句、关键词预填书名，直接保存成一条规则', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '【个人汉化】若能成为你 第8话');
    await pumpRulesPage(tester, c.id);

    expect(find.text('更新规则'), findsOneWidget);
    expect(find.textContaining('查找未收录的新帖，按规则自动归入合集。'), findsOneWidget);
    expect(find.textContaining('每条帖子仅会被命中一次'), findsOneWidget);
    // 预填只是输入框里的初始文字
    expect(find.text('若能成为你'), findsOneWidget);
    expect(find.text('规则 1'), findsOneWidget);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final rules = store.byId(c.id)!.updateRules;
    expect(rules.length, 1);
    expect(rules.single.keyword, '若能成为你');
    expect(rules.single.chaptersOnly, isTrue);
    expect(find.text('打开更新规则'), findsOneWidget, reason: '保存后回到上一页');
    await drain(tester);
  });

  testWidgets('更新规则页：不动就返回，不落规则也不问放弃', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    await pumpRulesPage(tester, c.id);

    await tester.tap(find.byType(YmBackButton));
    await tester.pumpAndSettle();
    expect(find.text('放弃修改'), findsNothing);
    expect(store.byId(c.id)!.updateRules, isEmpty);
    await drain(tester);
  });

  testWidgets('更新规则页：目标组 / 排除词 / 作者 / 话数一次保存', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    final g = store.addGroup(c.id, '番外')!;
    await pumpRulesPage(tester, c.id);

    // 四个输入框按顺序：更新源 / 关键词 / 排除词 / 作者
    await tester.enterText(find.byType(TextField).at(2), '番外、公告');
    await tester.enterText(find.byType(TextField).at(3), 'ろここ');
    await tester.pumpAndSettle();

    await tester.tap(find.text('第一个分组'));
    await tester.pumpAndSettle();
    expect(find.text('番外'), findsOneWidget);
    await tester.tap(find.text('番外'));
    await tester.pumpAndSettle();
    expect(find.text('番外'), findsOneWidget, reason: '选完显示已选的分组');

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final rule = store.byId(c.id)!.updateRules.single;
    expect(rule.targetGroupId, g);
    expect(rule.exclude, <String>['番外', '公告']);
    expect(rule.authorName, 'ろここ');
    expect(rule.chaptersOnly, isFalse);
    await drain(tester);
  });

  testWidgets('更新规则页：多条按顺序保存，删一条不影响另一条', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    store.setUpdateRules(c.id, <UpdateRule>[const UpdateRule(keyword: '甲')]);
    store.markChecked(c.id);
    final checkedAt = store.byId(c.id)!.lastCheckedAt;
    await pumpRulesPage(tester, c.id);

    await tester.tap(find.text('加一条规则'));
    await tester.pumpAndSettle();
    expect(find.text('规则 1'), findsOneWidget);
    expect(find.text('规则 2'), findsOneWidget);

    // 第二张卡的关键词是第 5 个输入框（来源一个 + 每张卡三个）
    await tester.enterText(find.byType(TextField).at(4), '乙');
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(
      store.byId(c.id)!.updateRules.map((r) => r.keyword),
      <String>['甲', '乙'],
      reason: '规则按数组顺序执行，新加的排在后面',
    );

    // 再进：删掉第一条，剩下那条原样保留
    await tester.tap(find.text('打开更新规则'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(store.byId(c.id)!.updateRules.single.keyword, '乙');

    // 再进：删光 → 「检查更新」回灰显，上次检查时间不连带清
    await tester.tap(find.text('打开更新规则'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.text('还没有规则。加一条后，菜单里的「检查更新」就能用。'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(store.byId(c.id)!.updateRules, isEmpty);
    expect(store.byId(c.id)!.lastCheckedAt, checkedAt, reason: '删规则不连带清上次检查');
    expect(find.text('打开更新规则'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('更新规则页：有源时来源卡已填、不摆预填卡；清空保存 = 退订并回灰显',
      (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '若能成为你');
    store.setUpdateSource(c.id, '532897');
    await pumpPage(tester, ForumCollectionPage(collectionId: c.id));

    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    expect(find.text('先设置更新规则'), findsNothing, reason: '有源即可检查');
    await tester.tap(find.text('设置更新规则'));
    await tester.pumpAndSettle();

    expect(find.text('更新源'), findsOneWidget);
    expect(find.text('532897'), findsOneWidget);
    expect(find.text('检查更新时会先看这个帖子有没有新内容。'), findsOneWidget);
    expect(find.text('规则 1'), findsNothing, reason: '有源不摆关键词预填卡');
    expect(find.textContaining('还没有规则'), findsNothing);

    // 来源输入框是第一个文本框；清空并保存
    await tester.enterText(find.byType(TextField).first, '');
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(store.byId(c.id)!.updateSourceTid, isEmpty);

    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    expect(find.text('先设置更新规则'), findsOneWidget, reason: '退订后回灰显');
    await drain(tester);
  });

  testWidgets('检查更新：只有更新源也可点，进度总数含源', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    store.setUpdateSource(c.id, '532897');
    final checker = _CountingChecker(gate: Completer<CollectionUpdateResult>());

    await pumpPage(
      tester,
      ForumCollectionPage(collectionId: c.id, updateChecker: checker),
    );
    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    expect(find.text('先设置更新规则'), findsNothing);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();

    expect(checker.calls, 1);
    expect(find.text('正在检查 1/1'), findsOneWidget);

    checker.gate!.complete(const CollectionUpdateResult());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('已是最新'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await drain(tester);
  });

  testWidgets('结果弹层：来源候选副行写「来自更新源」', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    final g1 = store.byId(c.id)!.groups.first.id;
    final checker = _CountingChecker(
      result: CollectionUpdateResult(
        candidates: <CollectionUpdateCandidate>[
          CollectionUpdateCandidate(
            tid: '2',
            title: '第2话',
            ruleKeyword: '',
            targetGroupId: g1,
            fromSource: true,
          ),
        ],
      ),
    );

    await pumpPage(
      tester,
      ForumCollectionPage(collectionId: c.id, updateChecker: checker),
    );
    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置更新规则'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '532897');
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();

    expect(find.text('发现 1 条更新'), findsOneWidget);
    expect(find.textContaining('来自更新源'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await drain(tester);
  });

  testWidgets('从帖子导入：写入合集并登记更新源，弹层有告知句', (tester) async {
    final sourceHtml = _postHtmlFixture();
    var hits = 0;
    ForumHttp.debugHandler = (url) async {
      hits++;
      if (url.contains('tid=532897')) {
        return ForumRawResponse(status: 200, body: sourceHtml);
      }
      return ForumRawResponse(status: 200, body: '');
    };
    addTearDown(() {
      ForumHttp.debugHandler = (url) async =>
          ForumRawResponse(status: 200, body: '');
    });

    await pumpPage(
      tester,
      Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: TextButton(
              onPressed: () => showCollectionImportSheet(ctx),
              child: const Text('打开导入'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开导入'));
    await tester.pumpAndSettle();
    expect(find.text('从帖子导入'), findsOneWidget);

    await tester.tap(find.text('从帖子导入'));
    await tester.pumpAndSettle();
    expect(find.text('导入后将以此帖为更新源。'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '532897');
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入').last);
    await tester.pumpAndSettle();

    expect(find.text('导入完成'), findsOneWidget);
    expect(hits, 1, reason: 'JSON 导入是纯本地动作，不探活');
    expect(find.textContaining('个失效'), findsNothing);
    expect(find.textContaining('正在核对'), findsNothing);
    final store = ForumCollectionStore.instance;
    expect(store.collections.length, 1);
    expect(store.collections.single.updateSourceTid, '532897');
    expect(store.collections.single.name, '分享的合集');
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    await drain(tester);
  });

  testWidgets('从帖子导入：站外链接走站外抓取，更新源存原 URL', (tester) async {
    final sourceHtml = _postHtmlFixture();
    var forumHits = 0;
    ForumHttp.debugHandler = (url) async {
      forumHits++;
      return ForumRawResponse(status: 200, body: '');
    };
    final requested = <String>[];
    debugExternalSourceHandler = (url) async {
      requested.add(url);
      return sourceHtml;
    };
    addTearDown(() {
      debugExternalSourceHandler = null;
      ForumHttp.debugHandler = (url) async =>
          ForumRawResponse(status: 200, body: '');
    });
    const url = 'http://192.168.31.253:8000/thread.html';

    await pumpPage(
      tester,
      Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: TextButton(
              onPressed: () => showCollectionImportSheet(ctx),
              child: const Text('打开导入'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开导入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从帖子导入'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, url);
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入').last);
    await tester.pumpAndSettle();

    expect(find.text('导入完成'), findsOneWidget);
    expect(requested, <String>[url], reason: '绝对链接走站外抓取');
    expect(forumHits, 0, reason: '不该去碰论坛帖子接口');
    final store = ForumCollectionStore.instance;
    expect(store.collections.length, 1);
    expect(store.collections.single.updateSourceTid, url,
        reason: '更新源原样存 URL，检查更新时按同一判据分流');
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    await drain(tester);
  });

  testWidgets('粘贴 JSON 导入：零请求，结果只写条数', (tester) async {
    var hits = 0;
    ForumHttp.debugHandler = (url) async {
      hits++;
      return ForumRawResponse(status: 200, body: '');
    };
    addTearDown(() {
      ForumHttp.debugHandler = (url) async =>
          ForumRawResponse(status: 200, body: '');
    });

    await pumpPage(
      tester,
      Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: TextButton(
              onPressed: () => showCollectionImportSheet(ctx),
              child: const Text('打开导入'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开导入'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, _collectionJsonText());
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入').last);
    await tester.pumpAndSettle();

    expect(find.text('导入完成'), findsOneWidget);
    expect(find.textContaining('共 1 条'), findsOneWidget);
    expect(hits, 0, reason: 'JSON 导入不发任何请求');
    expect(find.textContaining('个失效'), findsNothing);
    expect(find.textContaining('正在核对'), findsNothing);
    expect(ForumCollectionStore.instance.collections.single.updateSourceTid, isEmpty,
        reason: '文件 / 粘贴导入不登记更新源');
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    await drain(tester);
  });

  testWidgets('粘贴 tid 列表：仍抓取补标题（探活路径回归）', (tester) async {
    var hits = 0;
    ForumHttp.debugHandler = (url) async {
      hits++;
      final tid = RegExp(r'tid=(\d+)').firstMatch(url)?.group(1) ?? '';
      return ForumRawResponse(status: 200, body: _plainThreadHtml(tid));
    };
    addTearDown(() {
      ForumHttp.debugHandler = (url) async =>
          ForumRawResponse(status: 200, body: '');
    });

    await pumpPage(
      tester,
      Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: TextButton(
              onPressed: () => showCollectionImportSheet(ctx),
              child: const Text('打开导入'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开导入'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '123');
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入').last);
    await tester.pumpAndSettle();

    expect(find.text('导入完成'), findsOneWidget);
    expect(hits, 1, reason: 'tid 列表没有标题，仍要抓一次补标题');
    expect(find.textContaining('正在核对 1 条'), findsOneWidget);
    final entry = ForumCollectionStore.instance.collections.single.flatEntries.single;
    expect(entry.title, '帖子 123');
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    await drain(tester);
  });

  testWidgets('从帖子导入：认不出内容时提示，不建合集', (tester) async {
    ForumHttp.debugHandler = (url) async =>
        ForumRawResponse(status: 200, body: '<div class="message">只有文字</div>');
    addTearDown(() {
      ForumHttp.debugHandler = (url) async =>
          ForumRawResponse(status: 200, body: '');
    });

    await pumpPage(
      tester,
      Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: TextButton(
              onPressed: () => showCollectionImportSheet(ctx),
              child: const Text('打开导入'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开导入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从帖子导入'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '532897');
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入').last);
    await tester.pumpAndSettle();

    expect(find.text('这个帖子里没有找到合集数据。'), findsOneWidget);
    expect(ForumCollectionStore.instance.collections, isEmpty);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    await drain(tester);
  });

  testWidgets('帖子页菜单：首楼有分享 JSON 时出现「导入合集」，点按导入并登记源',
      (tester) async {
    var hits = 0;
    ForumHttp.debugHandler = (url) async {
      hits++;
      return ForumRawResponse(status: 200, body: _threadWithShareHtml());
    };
    addTearDown(() {
      ForumHttp.debugHandler = (url) async =>
          ForumRawResponse(status: 200, body: '');
    });

    await pumpPage(tester, const ForumThreadPage(tid: '532897'));
    expect(hits, 1, reason: '页面正常加载一次，检测不额外发请求');

    await tester.tap(find.bySemanticsLabel('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('导入合集「分享的合集」'), findsOneWidget);

    await tester.tap(find.text('导入合集「分享的合集」'));
    await tester.pumpAndSettle();
    expect(find.text('导入完成'), findsOneWidget);
    expect(hits, 1, reason: '导入是纯本地动作，不再探活');

    final c = ForumCollectionStore.instance.collections.single;
    expect(c.name, '分享的合集');
    expect(c.updateSourceTid, '532897', reason: '以当前帖为更新源');
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    await drain(tester);
  });

  testWidgets('帖子页菜单：首楼没有分享 JSON 时不出现导入项', (tester) async {
    var hits = 0;
    ForumHttp.debugHandler = (url) async {
      hits++;
      return ForumRawResponse(status: 200, body: _plainThreadHtml('557609'));
    };
    addTearDown(() {
      ForumHttp.debugHandler = (url) async =>
          ForumRawResponse(status: 200, body: '');
    });

    await pumpPage(tester, const ForumThreadPage(tid: '557609'));
    await tester.tap(find.bySemanticsLabel('更多操作'));
    await tester.pumpAndSettle();
    expect(find.textContaining('导入合集'), findsNothing);
    expect(hits, 1);
    await tester.tapAt(const Offset(10, 700));
    await tester.pumpAndSettle();
    await drain(tester);
  });

  testWidgets('帖子页第 2 页：不展示导入项，也不为探测发请求', (tester) async {
    var hits = 0;
    ForumHttp.debugHandler = (url) async {
      hits++;
      return ForumRawResponse(status: 200, body: _threadWithShareHtml());
    };
    addTearDown(() {
      ForumHttp.debugHandler = (url) async =>
          ForumRawResponse(status: 200, body: '');
    });

    await pumpPage(
      tester,
      const ForumThreadPage(tid: '532897', initialPage: 2),
    );
    expect(hits, 1, reason: '只拉了第 2 页');

    await tester.tap(find.bySemanticsLabel('更多操作'));
    await tester.pumpAndSettle();
    expect(find.textContaining('导入合集'), findsNothing);
    expect(hits, 1, reason: '第 2 页不探测首楼');
    await tester.tapAt(const Offset(10, 700));
    await tester.pumpAndSettle();
    await drain(tester);
  });

  testWidgets('检查中：进度在弹层里，页面被盖住，取消要走确认', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    store.setUpdateRules(c.id, <UpdateRule>[const UpdateRule(keyword: '甲')]);
    final checker = _CountingChecker(gate: Completer<CollectionUpdateResult>());

    await pumpPage(
      tester,
      ForumCollectionPage(collectionId: c.id, updateChecker: checker),
    );
    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    await tester.tap(find.text('检查更新'));
    // 闸门没放行：检查一直停在第一条规则上
    await tester.pumpAndSettle();

    // 进度在弹层正文里，副行不动
    expect(find.text('正在检查 1/1'), findsOneWidget);
    expect(find.text('空合集'), findsOneWidget, reason: '副行仍是原本的副行');

    // 点空白不关弹层，先问一句
    await tester.tapAt(const Offset(10, 120));
    await tester.pumpAndSettle();
    expect(find.text('放弃检查？'), findsOneWidget);

    // 取消 = 继续检查：弹层还在，也不再发第二次请求
    await tester.tap(find.widgetWithText(YmDialogButton, '取消'));
    await tester.pumpAndSettle();
    expect(find.text('放弃检查？'), findsNothing);
    expect(find.text('正在检查 1/1'), findsOneWidget);
    expect(checker.calls, 1, reason: '检查中再点一次不发请求');

    // 放弃 = 关弹层、丢掉这一轮，且不占 60 秒锁（可以立刻重来）
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('放弃检查？'), findsOneWidget);
    await tester.tap(find.widgetWithText(YmDialogButton, '放弃'));
    await tester.pumpAndSettle();
    expect(find.text('正在检查 1/1'), findsNothing);
    expect(find.text('已是最新'), findsNothing, reason: '放弃不算跑完，不报结论');

    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(checker.calls, 2, reason: '放弃的那轮不占锁，能立刻再来一次');

    checker.gate!.complete(const CollectionUpdateResult());
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    await drain(tester);
  });

  testWidgets('检查中：确认框开着时检查跑完，先收场再关弹层', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    final g1 = store.byId(c.id)!.groups.first.id;
    store.setUpdateRules(c.id, <UpdateRule>[const UpdateRule(keyword: '甲')]);
    final checker = _CountingChecker(gate: Completer<CollectionUpdateResult>());

    await pumpPage(
      tester,
      ForumCollectionPage(collectionId: c.id, updateChecker: checker),
    );
    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();

    // 确认框开着的时候，检查跑完了
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('放弃检查？'), findsOneWidget);
    checker.gate!.complete(CollectionUpdateResult(
      candidates: <CollectionUpdateCandidate>[
        CollectionUpdateCandidate(
          tid: '2',
          title: '第2话',
          ruleKeyword: '甲',
          targetGroupId: g1,
        ),
      ],
      rulesRun: 1,
    ));
    await tester.pumpAndSettle();

    // 弹层不能被那一问顶掉，否则结果就丢了
    expect(find.text('放弃检查？'), findsOneWidget);
    expect(find.text('正在检查 1/1'), findsOneWidget);

    // 取消放弃：这一问收场后弹层才关，接着开结果弹层
    await tester.tap(find.widgetWithText(YmDialogButton, '取消'));
    await tester.pumpAndSettle();
    expect(find.text('放弃检查？'), findsNothing);
    expect(find.text('正在检查 1/1'), findsNothing);
    expect(find.text('发现 1 条更新'), findsOneWidget);

    await tester.tap(find.text('加入 1 条'));
    await tester.pumpAndSettle();
    expect(store.byId(c.id)!.groups.first.entries.map((e) => e.tid), <String>['2']);
    await tester.pump(const Duration(seconds: 2));
    await drain(tester);
  });

  testWidgets('结果弹层：点空白先问「放弃更新？」，取消继续勾，放弃才关', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    final g1 = store.byId(c.id)!.groups.first.id;
    store.setUpdateRules(c.id, <UpdateRule>[const UpdateRule(keyword: '甲')]);
    final checker = _CountingChecker(
      result: CollectionUpdateResult(
        candidates: <CollectionUpdateCandidate>[
          CollectionUpdateCandidate(
            tid: '2',
            title: '第2话',
            ruleKeyword: '甲',
            targetGroupId: g1,
          ),
        ],
        rulesRun: 1,
      ),
    );

    await pumpPage(
      tester,
      ForumCollectionPage(collectionId: c.id, updateChecker: checker),
    );
    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('发现 1 条更新'), findsOneWidget);

    // 误触空白：不直接关，先问
    await tester.tapAt(const Offset(10, 120));
    await tester.pumpAndSettle();
    expect(find.text('放弃更新？'), findsOneWidget);
    expect(find.text('检查结果将不会保留'), findsOneWidget);

    // 取消：弹层留着，勾选也留着
    await tester.tap(find.widgetWithText(YmDialogButton, '取消'));
    await tester.pumpAndSettle();
    expect(find.text('放弃更新？'), findsNothing);
    expect(find.text('加入 1 条'), findsOneWidget);

    // 放弃：关掉，一条都不落库
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('放弃更新？'), findsOneWidget);
    await tester.tap(find.widgetWithText(YmDialogButton, '放弃'));
    await tester.pumpAndSettle();
    expect(find.text('发现 1 条更新'), findsNothing);
    expect(store.byId(c.id)!.groups.first.entries, isEmpty);
    await tester.pump(const Duration(seconds: 2));
    await drain(tester);
  });

  testWidgets('结果弹层：默认全勾、取消单条后数字变、全选两向都对', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    final g1 = store.byId(c.id)!.groups.first.id;
    store.setUpdateRules(c.id, <UpdateRule>[const UpdateRule(keyword: '甲')]);
    final checker = _CountingChecker(
      result: CollectionUpdateResult(
        candidates: <CollectionUpdateCandidate>[
          CollectionUpdateCandidate(
            tid: '2',
            title: '第2话',
            ruleKeyword: '甲',
            targetGroupId: g1,
          ),
          CollectionUpdateCandidate(
            tid: '3',
            title: '第3话',
            ruleKeyword: '甲',
            targetGroupId: g1,
          ),
        ],
        rulesRun: 1,
      ),
    );

    await pumpPage(
      tester,
      ForumCollectionPage(collectionId: c.id, updateChecker: checker),
    );
    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();

    expect(find.text('发现 2 条更新'), findsOneWidget);
    expect(find.text('加入 2 条'), findsOneWidget);
    expect(find.text('取消全选'), findsOneWidget);

    // 取消一条
    await tester.tap(find.text('第2话'));
    await tester.pumpAndSettle();
    expect(find.text('加入 1 条'), findsOneWidget);
    expect(find.text('全选'), findsOneWidget);

    // 全选 → 回到两条
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    expect(find.text('加入 2 条'), findsOneWidget);

    // 取消全选 → 0 条，确认钮不可点
    await tester.tap(find.text('取消全选'));
    await tester.pumpAndSettle();
    expect(find.text('加入 0 条'), findsOneWidget);

    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加入 2 条'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('已加入 2 条'), findsOneWidget);
    final after = store.byId(c.id)!;
    expect(after.groups.first.entries.map((e) => e.tid), <String>['2', '3']);
    // 检查成功完成后才写 lastCheckedAt
    expect(after.lastCheckedAt, greaterThan(0));
    await tester.pump(const Duration(seconds: 2));
    await drain(tester);
  });

  testWidgets('内页头：类型小片与「上次检查」只在有值时出现', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    store.addEntry(collectionId: c.id, tid: '11', title: '第1话');

    await pumpPage(tester, ForumCollectionPage(collectionId: c.id));
    expect(find.textContaining('上次检查'), findsNothing);
    expect(find.text('漫画'), findsNothing);

    store.setKind(c.id, '漫画');
    store.markChecked(c.id);
    await tester.pumpAndSettle();
    expect(find.text('漫画'), findsOneWidget);
    expect(find.textContaining('上次检查：'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('检查失败：给错误提示，不写 lastCheckedAt、不加条目', (tester) async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    store.setUpdateRules(c.id, <UpdateRule>[const UpdateRule(keyword: '甲')]);
    final checker = _CountingChecker(
      result: const CollectionUpdateResult(rulesRun: 1, rulesFailed: 1, errorCode: 'WAF'),
    );

    await pumpPage(
      tester,
      ForumCollectionPage(collectionId: c.id, updateChecker: checker),
    );
    await tester.tap(find.byType(YmMenuIconTrigger));
    await tester.pumpAndSettle();
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();

    expect(find.text('论坛正在安全验证，约 30 秒后再试'), findsOneWidget);
    expect(find.text('已是最新'), findsNothing, reason: '失败不能报「已是最新」');
    expect(store.byId(c.id)!.lastCheckedAt, 0);
    expect(store.byId(c.id)!.entryCount, 0);
    await tester.pump(const Duration(seconds: 2));
    await drain(tester);
  });
}

/// 检查更新的假实现：记调用次数，可挂一个闸门让「检查中」停在那里。
class _CountingChecker implements CollectionUpdateChecker {  _CountingChecker({this.result = const CollectionUpdateResult(), this.gate});

  final CollectionUpdateResult result;
  final Completer<CollectionUpdateResult>? gate;
  int calls = 0;

  @override
  Future<CollectionUpdateResult> check(
    Collection collection, {
    void Function(int done, int total)? onProgress,
    bool Function()? shouldStop,
  }) {
    calls++;
    final total = collection.updateRules.length +
        (collection.updateSourceTid.isNotEmpty ? 1 : 0);
    onProgress?.call(1, total);
    final pending = gate;
    if (pending != null) return pending.future;
    return Future<CollectionUpdateResult>.value(result);
  }
}

/// 一份 v3 导出文本（分享帖里的合集数据）。
String _collectionJsonText() => const JsonEncoder.withIndent('  ').convert(
      <String, Object?>{
        'schema': 'yamibo.collection/3',
        'name': '分享的合集',
        'groups': <Object?>[
          <String, Object?>{
            'name': '正篇',
            'entries': <Object?>[
              <String, Object?>{'tid': '1', 'title': '第1话'},
            ],
          },
        ],
      },
    );

/// 按帖子纯文本的转义规则（htmlspecialchars + 换行变 <br>）包一遍。
String _escapedPostText(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('\n', '<br>');

/// 首楼只有 message 容器的分享帖（从帖子导入弹层用）。
String _postHtmlFixture() =>
    '<div class="message">${_escapedPostText(_collectionJsonText())}</div>';

/// 能当帖子页正常解析的最小 HTML（标题 + 一楼）。
String _plainThreadHtml(String tid, {String title = '帖子 123'}) =>
    '<div class="view_tit">$title</div>'
    '<div class="plc cl" id="pid${tid}100">'
    '<div class="message">正文</div>'
    '</div>';

/// 首楼带分享 JSON 的帖子页。
String _threadWithShareHtml({String tid = '532897'}) =>
    '<div class="view_tit">分享帖</div>'
    '<div class="plc cl" id="pid${tid}100">'
    '<div class="message">${_escapedPostText(_collectionJsonText())}</div>'
    '</div>';
