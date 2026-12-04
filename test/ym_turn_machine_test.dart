// 翻页状态机（`lib/design/gesture/ym_turn_machine.dart`）的纯逻辑测试。
//
// 不建 widget 树：状态机不持 context / 不 setState，位移与弹簧都是纯计算，
// 直接 begin → update → end → advance 就能把四条契约钉死：
// 「决定即提交」「flush 结算」「速度方向」「阈值边界」「边界阻尼」「二段式」。
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_flutter/design/gesture/ym_turn_machine.dart';

const Size viewport = Size(400, 800);

/// 一台机器 + 一根手指（focal 自己累计，和真机 ScaleUpdateDetails 同口径）。
class Harness {
  Harness({
    this.canPrev = true,
    this.canNext = true,
    this.zoomed = false,
    this.edgeDir = 0,
    this.verticalCloses = false,
    this.reverseX = false,
    this.canScrollV = false,
    this.edgeResistance = 1,
    this.axisDominance = 1,
  }) {
    restart();
  }

  final bool canPrev;
  final bool canNext;
  final bool zoomed;
  final int edgeDir;
  final bool verticalCloses;
  final bool reverseX;
  final bool canScrollV;
  final double edgeResistance;
  final double axisDominance;

  final YmTurnMachine m = YmTurnMachine();
  Offset focal = viewport.center(Offset.zero);

  /// 新手势落下（等价宿主的 `_onScaleStart`：先 flush 再 begin）。
  void restart() {
    m.flush();
    focal = viewport.center(Offset.zero);
    m.begin(
      pointerCount: 1,
      focal: focal,
      viewport: viewport,
      zoomed: zoomed,
      scale: 1,
      canTurnPrev: canPrev,
      canTurnNext: canNext,
      edgeDir: edgeDir,
      verticalCloses: verticalCloses,
      reverseX: reverseX,
      canScrollV: canScrollV,
      edgeResistance: edgeResistance,
      axisDominance: axisDominance,
    );
  }

  void drag(double dx, {double dy = 0}) {
    focal += Offset(dx, dy);
    m.update(focal: focal, delta: Offset(dx, dy), pointerCount: 1);
  }

  /// 带指针数的位移（两指捏合时用）。
  void dragWith(int pointers, double dx, {double dy = 0}) {
    focal += Offset(dx, dy);
    m.update(focal: focal, delta: Offset(dx, dy), pointerCount: pointers);
  }

  /// 一帧一帧把弹簧推完（测试里的 pumpAndSettle 对自持弹簧没有意义）。
  void settleFrames({int max = 240}) {
    for (var i = 0; i < max && m.animating; i++) {
      m.advance(1 / 60);
    }
  }
}

void main() {
  test('flush：决定翻页后立刻结算，页码差值写定且位移归零', () {
    final h = Harness();
    h.drag(-200);
    h.m.end(pointerCount: 0, velocity: Offset.zero);
    expect(h.m.phase, YmTurnPhase.turning, reason: '过阈值即进入转场');
    expect(h.m.committedDelta, 1, reason: '决定即提交，不等动画跑完');
    expect(h.m.drag, isNot(0), reason: '动画还没跑，位移仍在途中');

    h.m.flush();
    expect(h.m.drag, 0);
    expect(h.m.phase, YmTurnPhase.idle);
    expect(h.m.animating, isFalse, reason: 'flush 必须把弹簧停掉');
    expect(h.m.takeCommitted(), 1, reason: '增量保留给宿主取走');
    expect(h.m.committedDelta, 0, reason: '取走即清');
  });

  test('速度承接：位移近零时，甩动方向决定翻哪一页，弹簧朝同侧走', () {
    final forward = Harness();
    forward.m.end(pointerCount: 0, velocity: const Offset(-1200, 0));
    expect(forward.m.committedDelta, 1, reason: '向左甩 = 下一页');
    expect(forward.m.phase, YmTurnPhase.turning);
    forward.m.advance(0.05);
    expect(forward.m.drag, lessThan(0), reason: '弹簧目标在 −屏宽');

    final back = Harness();
    back.m.end(pointerCount: 0, velocity: const Offset(1200, 0));
    expect(back.m.committedDelta, -1, reason: '向右甩 = 上一页');
    back.m.advance(0.05);
    expect(back.m.drag, greaterThan(0), reason: '弹簧目标在 +屏宽');
  });

  test('阈值边界：0.179 屏宽不翻、0.181 屏宽翻（turnDistanceRatio 生效）', () {
    final under = Harness();
    under.drag(-(viewport.width * 0.179));
    under.m.end(pointerCount: 0, velocity: Offset.zero);
    expect(under.m.committedDelta, 0);
    expect(under.m.phase, YmTurnPhase.settling, reason: '不过阈值走回弹');

    final over = Harness();
    over.drag(-(viewport.width * 0.181));
    over.m.end(pointerCount: 0, velocity: Offset.zero);
    expect(over.m.committedDelta, 1);
    expect(over.m.phase, YmTurnPhase.turning);
  });

  test('轻拽回弹不产生积压：三次反向轻拽后位移归零、页码不动', () {
    final h = Harness();
    for (var i = 0; i < 3; i++) {
      h.restart();
      h.drag(50); // 400×0.18 = 72 的阈值以内
      h.m.end(pointerCount: 0, velocity: Offset.zero);
      expect(h.m.committedDelta, 0, reason: '第 ${i + 1} 次不该翻页');
      h.settleFrames();
      expect(h.m.drag, 0, reason: '回弹必须真的落回 0');
      expect(h.m.animating, isFalse);
      expect(h.m.settled, isTrue);
    }
    expect(h.m.committedDelta, 0, reason: '回弹跑完不自己翻页');
  });

  test('边界阻尼：只看本次方向，首帧就生效；不给阻尼时照旧 1:1', () {
    final viewer = Harness(canPrev: false, edgeResistance: 0.3);
    viewer.drag(40);
    expect(viewer.m.drag, closeTo(12, 0.001), reason: '首图往右拉的第一次位移就带阻尼');
    viewer.drag(-100); // 反向：不阻尼
    expect(viewer.m.drag, closeTo(-88, 0.001), reason: '往回拖不受阻力');

    final reader = Harness(canPrev: false);
    reader.drag(40);
    expect(reader.m.drag, 40, reason: '阅读器不启用阻尼（首末页照旧跟手）');
  });

  test('二段式：起手已顶边 + 朝外划才接管翻页', () {
    final h = Harness(zoomed: true, edgeDir: 1);
    h.drag(-40); // 起手先接管（超过 axisLockPx 即可，不用等过阈值）
    expect(h.m.turnDrag, isTrue);
    expect(h.m.drag, -40);
    h.drag(-80); // 一共 120 > 400×0.18
    h.m.end(pointerCount: 0, velocity: Offset.zero);
    expect(h.m.committedDelta, 1);
  });

  test('二段式：起手没顶边时横划只平移，整手都不翻页', () {
    final h = Harness(zoomed: true);
    h.drag(-200);
    expect(h.m.turnDrag, isFalse);
    expect(h.m.drag, 0, reason: '放大态位移归宿主平移，状态机不记账');
    h.m.end(pointerCount: 0, velocity: Offset.zero);
    expect(h.m.committedDelta, 0);
  });

  test('竖划：关闭宿主过阈值给 closeRequested，不过阈值弹回', () {
    final close = Harness(verticalCloses: true);
    close.drag(0, dy: 200);
    close.m.end(pointerCount: 0, velocity: Offset.zero);
    expect(close.m.takeCloseRequest(), isTrue);
    expect(close.m.closeRequested, isFalse, reason: '取走即清');

    final back = Harness(verticalCloses: true);
    back.drag(0, dy: 60);
    back.m.end(pointerCount: 0, velocity: Offset.zero);
    expect(back.m.closeRequested, isFalse);
    back.settleFrames();
    expect(back.m.closeDrag, 0);
  });

  test('纵向归宿主：不启用关闭通道时不记位移，只报轴', () {
    final h = Harness(canScrollV: true);
    h.drag(0, dy: 200);
    expect(h.m.axis, YmTurnAxis.vertical);
    expect(h.m.closeDrag, 0);
  });

  test('定轴：竖向要赢够倍数才算竖，斜划不被误判', () {    // 32 横 / 43 竖（1.34 倍）：纯比大小算竖，1.4 倍门槛算横。
    final plain = Harness(verticalCloses: true);
    plain.drag(-32, dy: 43);
    expect(plain.m.axis, YmTurnAxis.vertical, reason: '1.0 时竖向位移大就算竖');
    expect(plain.m.drag, 0, reason: '判竖后横向位移不进拖拽');

    final slanted = Harness(verticalCloses: true, axisDominance: 1.4);
    slanted.drag(-32, dy: 43);
    expect(slanted.m.axis, YmTurnAxis.horizontal, reason: '没赢够 1.4 倍就按横向翻页');
    expect(slanted.m.closeDrag, 0, reason: '不落进关闭通道');
    expect(slanted.m.drag, -32);
  });

  test('捏合松手：本手见过两指，就不按抬指速度翻页', () {
    // 从 1x 开始捏合：起手快照 zoomed 为 false，位移为 0，抬指速度朝下一页。
    final h = Harness();
    h.dragWith(2, -30);
    h.dragWith(2, -30);
    h.m.end(pointerCount: 0, velocity: const Offset(-1200, 0));
    expect(h.m.committedDelta, 0, reason: '两指外扩的抬指速度不许当甩动');
    expect(h.m.animating, isFalse, reason: '没有弹簧要跑');
    expect(h.m.phase, YmTurnPhase.idle);
    expect(h.m.axis, YmTurnAxis.none);
  });

  test('捏合松手：中等速度也不弹回，位移恒为 0（不抖）', () {
    final h = Harness();
    h.dragWith(2, -30);
    h.dragWith(2, -30);
    h.m.end(pointerCount: 0, velocity: const Offset(300, 0));
    expect(h.m.animating, isFalse, reason: '速度不够翻页时也不许起回弹弹簧');
    for (var i = 0; i < 30; i++) {
      h.m.advance(1 / 60);
      expect(h.m.drag, 0, reason: '第 ${i + 1} 帧：位移应恒为 0');
    }
    expect(h.m.phase, YmTurnPhase.idle);
  });

  /// 同一物理手势里重新起手（抬走一根后剩下那根移动，Flutter 重派 onStart）。
  /// 刻意**不** flush：宿主会自己判断该不该 flush（见 [YmTurnMachine.handLocked]）。
  void reopen(YmTurnMachine m, Offset focal, {bool zoomed = false}) {
    m.begin(
      pointerCount: 1,
      focal: focal,
      viewport: viewport,
      zoomed: zoomed,
      scale: 1,
      canTurnPrev: true,
      canTurnNext: true,
    );
  }

  test('整手锁页：抬走一根手指的那次 end 不判翻页', () {
    final h = Harness();
    h.dragWith(2, -30);
    h.dragWith(2, -30);
    // 两指捏合后快速抽手：先抬走一根，速度上千也是「这根自己的速度」
    h.m.end(pointerCount: 1, velocity: const Offset(-1200, 0));
    expect(h.m.committedDelta, 0, reason: '抬走一根不算整手结束，不许判速度翻页');
    expect(h.m.handLocked, isTrue, reason: '手指没全离开，锁必须粘住');
  });

  test('整手锁页：抬走一根后，剩下那根被重开的新手势滑到天边也不翻页', () {
    final h = Harness();
    h.dragWith(2, -30);
    h.dragWith(2, -30);
    h.m.end(pointerCount: 1, velocity: const Offset(-1200, 0));
    // 剩下那根重新起手（同一物理手势内 onStart 再派发一次），横滑 200px（阈值 72）
    reopen(h.m, viewport.center(Offset.zero));
    h.drag(-200);
    h.m.end(pointerCount: 0, velocity: const Offset(-900, 0));
    expect(h.m.committedDelta, 0,
        reason: '整手锁页：这一手出现过两指，直到手指全离开都不许换页');
    expect(h.m.drag, 0, reason: '锁住时位移清零，不留给下一帧');
    expect(h.m.handLocked, isFalse, reason: '手指全离开，锁释放');
  });

  test('整手锁页：捏合缩回 1x 后，慢手指抽手前的蹭动不许翻页', () {
    final h = Harness();
    h.m.begin(
      pointerCount: 2,
      focal: viewport.center(Offset.zero),
      viewport: viewport,
      zoomed: false,
      canTurnPrev: true,
      canTurnNext: true,
    );
    for (var i = 0; i < 3; i++) {
      h.dragWith(2, 0);
    }
    h.m.end(pointerCount: 1, velocity: const Offset(-1100, 0));
    // 倍率已缩回 1x，状态机这一手的 zoomed 快照仍是 false：慢手指的横蹭
    // 会一路落进横向判定，重开时若把记号擦掉就直接误翻页。
    reopen(h.m, viewport.center(Offset.zero));
    h.drag(-60);
    h.m.end(pointerCount: 0, velocity: const Offset(-900, 0));
    expect(h.m.committedDelta, 0, reason: '缩回 1x 后的抽手蹭动不许翻页');
  });

  test('整手锁页不是死锁：手指全离开后，下一手照常翻页', () {
    final h = Harness();
    h.dragWith(2, -30);
    h.m.end(pointerCount: 1, velocity: const Offset(-1200, 0));
    h.m.end(pointerCount: 0, velocity: Offset.zero);
    expect(h.m.handLocked, isFalse);
    // 新手势：宿主照规矩先 flush 再 begin
    h.restart();
    h.drag(-200);
    h.m.end(pointerCount: 0, velocity: Offset.zero);
    expect(h.m.committedDelta, 1, reason: '锁只锁这一手，下一手必须恢复正常翻页');
  });
}
