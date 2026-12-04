// 图片查看器的组件测试。
// 手势在测试里不真实缩放（测试环境没有平台指针合成捏合），这里钉的是结构：
// 计数、缩略条数量、跳图与轻拖回弹的判定路径。
// 取图请求头的正确性只能在真机上确认，不在测试环境验。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_flutter/design/gesture/ym_turn_feel.dart';
import 'package:yamibo_flutter/design/gesture/ym_turn_machine.dart';
import 'package:yamibo_flutter/design/theme.dart';
import 'package:yamibo_flutter/pages/forum/forum_image_viewer.dart';

Future<void> pumpViewer(WidgetTester tester, Widget page) async {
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
      home: Scaffold(body: page),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  const images = <String>['a.jpg', 'b.jpg', 'c.jpg'];
  const seven = <String>['a.jpg', 'b.jpg', 'c.jpg', 'd.jpg', 'e.jpg', 'f.jpg', 'g.jpg'];

  ForumImageViewerState stateOf(WidgetTester tester) =>
      tester.state<ForumImageViewerState>(find.byType(ForumImageViewer));

  /// 舞台一次横甩（逻辑宽 360：阈值 0.18×360 ≈ 64.8，400px 必过）。
  Future<void> swipe(WidgetTester tester, double dx) async {
    final g = await tester.startGesture(const Offset(300, 400));
    await tester.pump(const Duration(milliseconds: 16));
    await g.moveBy(Offset(dx * 0.2, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await g.moveBy(Offset(dx * 0.8, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await g.up();
    await tester.pump();
  }

  /// 双击放大到 2x（击点居中）。
  Future<void> doubleTapZoom(WidgetTester tester) async {
    await tester.tapAt(const Offset(180, 400));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(const Offset(180, 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('打开：计数 N/M 正确（initial 定位生效）；缩略条 3 枚', (tester) async {
    await pumpViewer(
      tester,
      const ForumImageViewer(images: images, initial: 1),
    );
    expect(find.text('2 / 3'), findsOneWidget, reason: '计数从 1 起算，落在 initial');
    expect(find.bySemanticsLabel('第1张缩略图'), findsOneWidget);
    expect(find.bySemanticsLabel('第2张缩略图'), findsOneWidget);
    expect(find.bySemanticsLabel('第3张缩略图'), findsOneWidget);
  });

  testWidgets('缩略条跳图：点第 3 枚 → 计数切到 3 / 3', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: images));
    expect(find.text('1 / 3'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('第3张缩略图'));
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
  });

  testWidgets('单图不显示缩略条（只有正片一张图）', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: <String>['only.jpg']));
    expect(find.text('1 / 1'), findsOneWidget);
    expect(find.bySemanticsLabel('第1张缩略图'), findsNothing);
  });

  testWidgets('轻拖向下没过阈值：弹回不关闭（查看器还在）', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: images));
    final stage = find.byType(ForumImageViewer);
    // 轻拖 60px（阈值 0.18 × 舞台高 ≈ 144px），松手应回弹
    final gesture = await tester.startGesture(tester.getCenter(stage));
    await gesture.moveBy(const Offset(0, 60));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget, reason: '查看器未关闭，计数原样');
  });

  testWidgets('单击切换沉浸：顶栏收起再呼出（0.1.22 补，与漫画阅读器同款）', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: images));
    double counterOpacity(WidgetTester t) => t
        .widget<AnimatedOpacity>(
          find.ancestor(of: find.text('1 / 3'), matching: find.byType(AnimatedOpacity)).first,
        )
        .opacity;
    expect(counterOpacity(tester), 1);
    // 单击舞台中部：工具栏收起（onTapUp 被双击识别的 300ms 裁判窗口压着，
    // 测试里要把假时钟推过窗口才触发）
    await tester.tap(find.byType(ForumImageViewer));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(counterOpacity(tester), 0, reason: '收起进沉浸（计数随顶栏一起淡出）');
    // 再单击：呼出
    await tester.tap(find.byType(ForumImageViewer));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(counterOpacity(tester), 1);
  });

  testWidgets('连滑不再重复：7 张连做 5 次横甩，计数单调递增到 6/7', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: seven));
    final state = stateOf(tester);
    expect(find.text('1 / 7'), findsOneWidget);

    var last = state.debugIndex;
    for (var i = 1; i <= 5; i++) {
      await swipe(tester, -400);
      // 「决定即提交」：松手当帧页码就前进一格，不靠动画收尾
      expect(state.debugIndex, last + 1,
          reason: '第 $i 次横甩必须只前进一格（上次 ${last + 1} / 7）');
      expect(find.text('${i + 1} / 7'), findsOneWidget);
      last = state.debugIndex;
      // 60ms 后下一手落下：动画还在途中也要能接着滑，页码不得积压
      await tester.pump(const Duration(milliseconds: 60));
    }
    await tester.pumpAndSettle();
    expect(find.text('6 / 7'), findsOneWidget, reason: '5 次滑完刚好停在第 6 张');
    expect(state.debugIndex, 5);
  });

  testWidgets('轻拽不过阈值：连续 3 次不翻页，回弹后计数不动', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: seven, initial: 2));
    final state = stateOf(tester);
    expect(find.text('3 / 7'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await tester.timedDragFrom(
        const Offset(120, 400),
        const Offset(50, 0),
        const Duration(milliseconds: 400),
      );
      await tester.pumpAndSettle();
      expect(state.debugIndex, 2, reason: '第 ${i + 1} 次轻拽不该翻页');
      expect(find.text('3 / 7'), findsOneWidget);
    }
    expect(state.debugPhase, YmTurnPhase.idle, reason: '回弹跑完不留下积压');
  });

  testWidgets('2x 放大后单指横滑：只平移不翻页', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: seven, initial: 1));
    final state = stateOf(tester);
    await doubleTapZoom(tester);
    expect(state.debugScale, closeTo(2, 0.01));

    await tester.timedDragFrom(
      const Offset(300, 400),
      const Offset(-200, 0),
      const Duration(milliseconds: 300),
    );
    await tester.pumpAndSettle();
    expect(state.debugIndex, 1, reason: '放大态横滑只平移');
    expect(find.text('2 / 7'), findsOneWidget);
  });

  testWidgets('放大态二段式：顶到边松手再滑才翻页；同一滑里顶到边不算', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: seven));
    final state = stateOf(tester);
    await doubleTapZoom(tester);
    expect(state.debugScale, closeTo(2, 0.01));

    // 第一滑：把图顶到右边（拖左 200 就到边界）就松手 —— 同一手不翻页
    await tester.timedDragFrom(
      const Offset(300, 400),
      const Offset(-200, 0),
      const Duration(milliseconds: 400),
    );
    await tester.pumpAndSettle();
    expect(state.debugIndex, 0, reason: '同一次滑动里顶到边不算翻页');

    // 第二滑：已在边界，朝外拖过阈值 → 翻到下一张并回 1x
    final g = await tester.startGesture(const Offset(300, 400));
    await tester.pump(const Duration(milliseconds: 40));
    for (var i = 0; i < 3; i++) {
      await g.moveBy(const Offset(-40, 0));
      await tester.pump(const Duration(milliseconds: 40));
    }
    await g.up();
    await tester.pump();
    expect(state.debugIndex, 1, reason: '第二滑才翻页');
    await tester.pumpAndSettle();
    expect(find.text('2 / 7'), findsOneWidget);
    expect(state.debugScale, 1, reason: '换图回到 1x');
  });

  testWidgets('首图反向拖：第一帧就带阻尼，不出现「先跟手再缩回」', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: seven));
    final state = stateOf(tester);

    final g = await tester.startGesture(const Offset(60, 400));
    await tester.pump(const Duration(milliseconds: 16));
    var moved = 0.0;
    for (var i = 0; i < 4; i++) {
      await g.moveBy(const Offset(25, 0));
      moved += 25;
      await tester.pump(const Duration(milliseconds: 16));
      expect(state.debugDrag, lessThanOrEqualTo(moved),
          reason: '第 ${i + 1} 帧：位移不得超过手指位移');
    }
    expect(state.debugDrag, lessThan(moved - 30),
        reason: '首图翻不上去：整段位移都按 0.3 阻尼走，不是「先等于 raw 再被缩回」');
    await g.up();
    await tester.pumpAndSettle();
    expect(state.debugDrag, 0, reason: '松手弹回原位');
  });

  testWidgets('斜划（每帧竖分量都压过横分量）仍按横向翻页，不落进关闭', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: seven, initial: 3));
    final state = stateOf(tester);
    final g = await tester.startGesture(const Offset(300, 400));
    await tester.pump(const Duration(milliseconds: 16));
    for (var i = 0; i < 20; i++) {
      await g.moveBy(Offset(-6, i.isEven ? 5 : 7.5));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(state.debugDrag, lessThan(0), reason: '1.34 倍以内的斜划算横划，位移记在横轴上');
    await g.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(ForumImageViewer), findsOneWidget, reason: '斜划不该关掉查看器');
    expect(state.debugIndex, 4, reason: '斜划照样翻到下一张');
  });

  testWidgets('起手死区：默认 panSlop 36（不再覆盖），24px 内不动、过 28px 才跟手',
      (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: seven, initial: 3));
    final state = stateOf(tester);
    final g = await tester.startGesture(const Offset(300, 400));
    await tester.pump(const Duration(milliseconds: 16));
    // 前 24px：默认死区里，画面一动不动（第 2 期收到 18 时这里就该跟上了）
    for (var i = 0; i < 12; i++) {
      await g.moveBy(const Offset(-2, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(state.debugDrag, 0,
        reason: '默认 panSlop 36：走 24px 卡片还不动（死区没被偷偷收紧）');
    // 继续走到 40px：死区吃掉前段，起步后位移只剩余量，不是 1:1 全跟手
    for (var i = 0; i < 8; i++) {
      await g.moveBy(const Offset(-2, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(state.debugDrag, isNot(0), reason: '过死区后必须跟手');
    expect(state.debugDrag.abs(), lessThan(24 - 8),
        reason: '40px 里前段被死区吃掉，只剩越过死区的那点余量');
    await g.up();
    await tester.pumpAndSettle();
  });

  testWidgets('捏合放大松手：不翻页、倍率不被拍回 1x', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: seven, initial: 3));
    final state = stateOf(tester);

    final a = await tester.startGesture(const Offset(150, 400));
    await tester.pump(const Duration(milliseconds: 16));
    final b = await tester.startGesture(const Offset(210, 400));
    await tester.pump(const Duration(milliseconds: 16));
    // 两指向外各走 60px：跨度 60 → 180，约 3x
    for (var i = 0; i < 6; i++) {
      await a.moveBy(const Offset(-10, 0));
      await b.moveBy(const Offset(10, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await tester.pump(const Duration(milliseconds: 16));
    await b.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(state.debugIndex, 3, reason: '捏合松手不该翻页');
    expect(state.debugScale, greaterThan(1.5), reason: '放大后的倍率不许被拍回 1x');
    expect(find.byType(ForumImageViewer), findsOneWidget);
  });

  /// 两指外扩到约 4x；带时间戳是为了让 VelocityTracker 真有样本
  /// （不带时间戳时松手速度恒为 0，甩动路径根本走不到，测了也白测）。
  Future<(TestGesture, TestGesture)> pinch3x(WidgetTester tester) async {
    final a = await tester.startGesture(const Offset(170, 400));
    await tester.pump(const Duration(milliseconds: 16));
    final b = await tester.startGesture(const Offset(190, 400));
    await tester.pump(const Duration(milliseconds: 16));
    for (var i = 0; i < 6; i++) {
      final ts = Duration(milliseconds: 16 + 10 * i);
      await a.moveTo(Offset(170 - 11.0 * (i + 1), 400), timeStamp: ts);
      await b.moveTo(Offset(190 + 11.0 * (i + 1), 400), timeStamp: ts);
      await tester.pump(const Duration(milliseconds: 10));
    }
    return (a, b);
  }

  testWidgets('捏合松手：不把抬指速度当甩动，图不自己飘一段', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: seven, initial: 3));
    final state = stateOf(tester);
    final (a, b) = await pinch3x(tester);
    final before = state.debugOffset;

    await tester.pump(const Duration(milliseconds: 4));
    // 两指先后松开（中间不留拖动）：整手作废，位移不许再变
    await a.up();
    await tester.pump(const Duration(milliseconds: 8));
    expect(state.debugOffset, before, reason: '抬第一根手指时就该停止接惯性');
    await b.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(state.debugOffset, before, reason: '松手后图不能自己再漂一段');
    expect(state.debugIndex, 3);
  });

  testWidgets('捏合后抬一指：剩下那指按普通单指拖动接管', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: seven, initial: 3));
    final state = stateOf(tester);
    final (a, b) = await pinch3x(tester);
    await a.up();
    await tester.pump(const Duration(milliseconds: 8));
    final p0 = state.debugOffset;

    var bx = 190 + 66.0;
    for (var i = 0; i < 6; i++) {
      bx -= 12;
      await b.moveTo(Offset(bx, 400),
          timeStamp: Duration(milliseconds: 200 + 16 * i));
      await tester.pump(const Duration(milliseconds: 16));
    }
    final p1 = state.debugOffset;
    expect(p1.dx - p0.dx, lessThan(-40), reason: '剩下的手指要能拖动图片');
    await b.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(state.debugOffset.dx, lessThan(p1.dx), reason: '单指松手照常有惯性');
  });

  /// 两指内收到约 0.43x（跨度 140 → 60）；带时间戳让速度样本真实。
  Future<(TestGesture, TestGesture)> pinchIn(WidgetTester tester) async {
    final a = await tester.startGesture(const Offset(110, 400));
    await tester.pump(const Duration(milliseconds: 16));
    final b = await tester.startGesture(const Offset(250, 400));
    await tester.pump(const Duration(milliseconds: 16));
    for (var i = 0; i < 5; i++) {
      final ts = Duration(milliseconds: 16 + 10 * i);
      await a.moveTo(Offset(110 + 8.0 * (i + 1), 400), timeStamp: ts);
      await b.moveTo(Offset(250 - 8.0 * (i + 1), 400), timeStamp: ts);
      await tester.pump(const Duration(milliseconds: 10));
    }
    return (a, b);
  }

  testWidgets('整手锁页：捏合缩小后抬走一根，剩下那根再横滑 120px 也不翻页', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: seven, initial: 3));
    final state = stateOf(tester);
    final (a, b) = await pinchIn(tester);
    await a.up();
    await tester.pump(const Duration(milliseconds: 16));

    // 剩下的那根继续左滑 120px（阈值 0.18×360 ≈ 65，早该翻了）
    var bx = 250 - 40.0;
    for (var i = 0; i < 6; i++) {
      bx -= 20;
      await b.moveTo(Offset(bx, 400),
          timeStamp: Duration(milliseconds: 200 + 16 * i));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await b.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(state.debugIndex, 3, reason: '整手锁页：这一手出现过两指，全抬完前不许换页');
    expect(state.debugScale, closeTo(1, 0.001), reason: '过缩松手要回到 1x');
    expect(find.text('4 / 7'), findsOneWidget);
  });

  testWidgets('过缩反馈：内收到极限卡在 overshrinkMin，不会无限缩小', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: seven, initial: 3));
    final state = stateOf(tester);
    final (a, b) = await pinchIn(tester);
    // 再狠一点：继续内收，倍率必须被 overshrinkMin 卡住
    for (var i = 0; i < 6; i++) {
      final ts = Duration(milliseconds: 120 + 10 * i);
      await a.moveTo(Offset(150 + 4.0 * (i + 1), 400), timeStamp: ts);
      await b.moveTo(Offset(210 - 4.0 * (i + 1), 400), timeStamp: ts);
      await tester.pump(const Duration(milliseconds: 10));
    }
    final floor = YmTurnFeel.viewer.overshrinkMin - 0.001;
    expect(state.debugScale, greaterThanOrEqualTo(floor));
    expect(state.debugScale, lessThan(1), reason: '手指还在屏上，过缩量先留着');
    await a.up();
    await tester.pump(const Duration(milliseconds: 16));
    await b.up();
    await tester.pumpAndSettle();
  });

  testWidgets('过缩期间横滑：位移在状态机里记账，但页码不动', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: seven, initial: 3));
    final state = stateOf(tester);
    final (a, b) = await pinchIn(tester);
    expect(state.debugScale, lessThan(1), reason: '先确认真的进过缩区');
    await a.up();
    await tester.pump(const Duration(milliseconds: 16));

    var bx = 250 - 40.0;
    for (var i = 0; i < 8; i++) {
      bx -= 20;
      await b.moveTo(Offset(bx, 400),
          timeStamp: Duration(milliseconds: 200 + 16 * i));
      await tester.pump(const Duration(milliseconds: 16));
      expect(state.debugIndex, 3, reason: '第 ${i + 1} 帧：过缩期间不许换页');
    }
    await b.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(state.debugIndex, 3);
  });

  testWidgets('过缩松手：220ms 内平滑回 1x，位移回到钳制区', (tester) async {
    await pumpViewer(tester, const ForumImageViewer(images: seven, initial: 3));
    final state = stateOf(tester);
    final (a, b) = await pinchIn(tester);
    await a.up();
    await tester.pump(const Duration(milliseconds: 16));
    await b.up();
    await tester.pump();
    expect(state.debugScale, lessThan(1), reason: '刚抬手时还在过缩区');
    await tester.pump(const Duration(milliseconds: 250));
    expect(state.debugScale, closeTo(1, 0.001), reason: '回弹终点必须是 1x');
    expect(state.debugOffset.dx, closeTo(0, 0.01), reason: '1x 下不许留平移量');
    expect(state.debugOffset.dy, closeTo(0, 0.01));
    expect(state.debugIndex, 3);
  });
}
