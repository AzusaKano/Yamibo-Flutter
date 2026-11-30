import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_flutter/design/theme.dart';
import 'package:yamibo_flutter/design/widgets/scroll_rail.dart';
import 'package:yamibo_flutter/design/widgets/sheet.dart';

/// 竖向滚动指示条的口径（2026-11-30 定）：
///
/// - 竖向可滚区域挂 iOS 式 Overlay 条（静止不显、滑动后显、停手淡出）；
/// - 横向一律不挂（胶囊横滑行、PageView 翻页）；
/// - 没有 controller 的滚动块跳过（拖不动的位置不值得出一条）。
///
/// 用真实 [MaterialApp] + 真实 `ScrollBehavior` 跑，不手包 CupertinoScrollbar，
/// 断的是「接管钩子后长什么样」，不是某个局部件的形状。
void main() {
  Widget host(Widget home) {
    final colors = ymPalette(YmThemeId.yamibo, Brightness.light);
    return MaterialApp(
      theme: buildYmTheme(colors, Brightness.light),
      // 与 app.dart 同一处接线：behavior 挂在 MaterialApp 上。
      scrollBehavior: const YmScrollBehavior(),
      // YmScope 挂 builder（与 app.dart 一致）：弹层是新路由，得在它上面。
      builder: (context, child) => YmScope(
        colors: colors,
        themeId: YmThemeId.yamibo,
        onThemeChanged: (_) {},
        child: child ?? const SizedBox.shrink(),
      ),
      home: Scaffold(body: home),
    );
  }

  List<Widget> rows(int n) => [
        for (var i = 0; i < n; i++)
          SizedBox(height: 60, child: Text('行 $i')),
      ];

  testWidgets('竖向 ListView（带 controller）：挂条，滚动后仍在且不抛断言', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(host(ListView(controller: scroll, children: rows(40))));

    expect(find.byType(CupertinoScrollbar), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pump();
    expect(find.byType(CupertinoScrollbar), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(scroll.offset, greaterThan(0));
  });

  testWidgets('横向 ListView：不挂条', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      host(ListView(
        scrollDirection: Axis.horizontal,
        controller: scroll,
        children: [
          for (var i = 0; i < 40; i++) SizedBox(width: 60, child: Text('列 $i')),
        ],
      )),
    );

    expect(find.byType(CupertinoScrollbar), findsNothing);
  });

  testWidgets('PageView（左右翻页）：不挂条', (tester) async {
    final pages = PageController();
    addTearDown(pages.dispose);
    await tester.pumpWidget(
      host(PageView(
        controller: pages,
        children: [for (var i = 0; i < 3; i++) Center(child: Text('第 $i 页'))],
      )),
    );

    expect(find.byType(CupertinoScrollbar), findsNothing);
  });

  testWidgets('滚动块没有显式 controller：不抛断言（Scrollable 自带兜底控制器）', (tester) async {
    // Scrollable 在 controller 为空时会自己造一个兜底 ScrollController 交给
    // ScrollableDetails，所以这条路径不会出现「controller 非空断言」问题；
    // behavior 里的空判断只为防御更老的 SDK。
    await tester.pumpWidget(
      host(SingleChildScrollView(primary: false, child: Column(children: rows(40)))),
    );

    expect(tester.takeException(), isNull);
  });

  testWidgets('普通 SingleChildScrollView：吃路由的 PrimaryScrollController，不抛断言', (tester) async {
    await tester.pumpWidget(
      host(SingleChildScrollView(child: Column(children: rows(40)))),
    );

    expect(find.byType(CupertinoScrollbar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  /* ------------------ 端部避让：贴哪边就让哪边（2026-12-01） ------------------ */

  /// 顶栏 / 底栏在页面里就是两块占位；列表贴不贴屏幕边，靠矩形自己算。
  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    const sysPad = EdgeInsets.only(top: 30, bottom: 20);
    final colors = ymPalette(YmThemeId.yamibo, Brightness.light);
    await tester.pumpWidget(
      MediaQuery(
        // size 要给：避让判的是「列表底边 vs 屏幕高」。
        data: MediaQueryData(
          padding: sysPad,
          size: tester.view.physicalSize / tester.view.devicePixelRatio,
        ),
        child: MaterialApp(
          theme: buildYmTheme(colors, Brightness.light),
          scrollBehavior: const YmScrollBehavior(),
          builder: (context, child) => YmScope(
            colors: colors,
            themeId: YmThemeId.yamibo,
            onThemeChanged: (_) {},
            child: child ?? const SizedBox.shrink(),
          ),
          home: Scaffold(body: page),
        ),
      ),
    );
    // 量矩形在首帧之后：多推一帧让 setState 落地。
    await tester.pump();
    await tester.pump();
  }

  EdgeInsets barPadding(WidgetTester tester) {
    final bar = find.byType(CupertinoScrollbar);
    expect(bar, findsOneWidget);
    final query = tester.widget<MediaQuery>(
      find.ancestor(of: bar, matching: find.byType(MediaQuery)).first,
    );
    return query.data.padding;
  }

  testWidgets('上下都有栏：两端都不避让', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await pumpPage(
      tester,
      Column(
        children: [
          const SizedBox(height: 60),
          Expanded(child: ListView(controller: scroll, children: rows(40))),
          const SizedBox(height: 56),
        ],
      ),
    );

    final pad = barPadding(tester);
    expect(pad.top, 0);
    expect(pad.bottom, 0);
  });

  testWidgets('只有顶栏：只让下方', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await pumpPage(
      tester,
      Column(
        children: [
          const SizedBox(height: 60),
          Expanded(child: ListView(controller: scroll, children: rows(40))),
        ],
      ),
    );

    final pad = barPadding(tester);
    expect(pad.top, 0, reason: '顶上有栏，列表没贴顶');
    expect(pad.bottom, 28, reason: '底下没栏，列表贴到底，端部要让开圆角');
  });

  testWidgets('全幅（无顶无底，如阅读器）：上下都让', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await pumpPage(tester, ListView(controller: scroll, children: rows(40)));

    final pad = barPadding(tester);
    expect(pad.top, 28);
    expect(pad.bottom, 28);
  });

  testWidgets('避让只作用于条：内容那份安全区原样保留', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await pumpPage(
      tester,
      Column(
        children: [
          const SizedBox(height: 60),
          Expanded(child: ListView(controller: scroll, children: rows(40))),
        ],
      ),
    );

    final contentQuery = tester.widget<MediaQuery>(
      find.ancestor(of: find.byType(ListView), matching: find.byType(MediaQuery)).first,
    );
    expect(contentQuery.data.padding, const EdgeInsets.only(top: 30, bottom: 20));
  });

  testWidgets('弹层内竖向列表：全局 behavior 对 overlay 路由同样生效', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);

    await tester.pumpWidget(
      host(Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () => showYmSheet<void>(
              context,
              builder: (_) => SizedBox(
                height: 320,
                child: ListView(controller: scroll, children: rows(40)),
              ),
            ),
            child: const Text('打开'),
          ),
        ),
      )),
    );

    // 页面本身没有滚动块 ⇒ 还没条
    expect(find.byType(CupertinoScrollbar), findsNothing);

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.byType(CupertinoScrollbar), findsOneWidget);
  });
}
