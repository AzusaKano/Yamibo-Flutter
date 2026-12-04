import 'dart:ui';

import 'package:flutter/physics.dart';

import 'ym_turn_feel.dart';

/// 手势通道里的阶段（宿主只读，别自己猜）。
enum YmTurnPhase {
  /// 没有进行中的动作。
  idle,

  /// 手指按着，位移还在手上（此时 [YmTurnMachine.drag] 跟手）。
  dragging,

  /// 已决定翻页，弹簧正把位移送向 ±视口宽（见注释里的「决定即提交」）。
  turning,

  /// 没过阈值：弹簧正把位移收回 0。
  settling,
}

/// 单指手势定出来的轴。
enum YmTurnAxis {
  /// 还没超过 [YmTurnFeel.axisLockPx]。
  none,

  /// 横向：翻页位移。
  horizontal,

  /// 纵向：查看器是「下拉关闭」，阅读器是「长图滚动」（交给宿主）。
  vertical,
}

/// 翻页 / 关闭 / 边界二滑的**纯状态机**。
///
/// 只依赖 `dart:ui` + `physics`（不 import `material.dart` / `widgets.dart`），
/// 不持 `BuildContext`、不 `setState`、不碰图片与缓存：宿主每帧喂 [advance]
/// 拿 [drag] 自己去画。
///
/// ## 两条不变式
///
/// 1. **页码「决定即提交」，动画只负责位移。** 决定翻页的那一刻
///    [committedDelta] 就写定，宿主据此改页码；本机**永远不**在动画收尾时
///    再补一次页码——收尾回调在转场被中断时不会执行，连滑时还会积压多个回调
///    同帧触发，页码一步跳到底、画面重复同一张。查看器在 [committedDelta]
///    写定的瞬间取走，阅读器留到 [settled]（时序不变）。
/// 2. **任何新动作前先 [flush]。** 新手势落下、双击缩放、缩略条跳图、切模式，
///    四个入口都必须先把「已决定但还没落地」的那一格结算掉。
///
/// 弹簧自己持 [Simulation]（纯计算，不需要 vsync），松手速度**必须**传进弹簧，
/// 否则快速甩动的手感全丢。
class YmTurnMachine {
  YmTurnMachine({this.feel = YmTurnFeel.standard});

  final YmTurnFeel feel;

  /* ------------------------------- 对外输出 ------------------------------- */

  YmTurnPhase phase = YmTurnPhase.idle;
  YmTurnAxis axis = YmTurnAxis.none;

  /// 当前图的屏幕横向位移（px）：负 = 往左走（LTR 翻下一页）。
  /// **坐标系**始终是「手势起手那一格」的坐标系（阅读器页轨口径），
  /// 宿主若在决定时就把页码提交了，渲染时要自己补上换过去的那一格宽度。
  double drag = 0;

  /// 竖划关闭位移（px，仅 `verticalCloses` 宿主用；向上有 0.25 阻尼）。
  double closeDrag = 0;

  /// 已决定、尚未被宿主取走的页码增量（+1 下一页 / −1 上一页）。
  int _committed = 0;
  bool _settled = false;
  bool _closeRequested = false;
  bool _canceled = false;

  int get committedDelta => _committed;

  /// 上一帧弹簧落地（宿主此时取走 [committedDelta]，阅读器靠它提交页码）。
  bool get settled => _settled;

  /// 竖划过了关闭阈值（取走即清）。
  bool get closeRequested => _closeRequested;

  /// 上一次 [update] 因为半路变捏合而丢弃了位移，宿主这一帧别做别的。
  bool get canceled => _canceled;

  /// 有弹簧在跑（宿主据此跑/停自己的 ticker）。
  bool get animating => _sim != null;

  /// 放大态「顶到边、松开、再滑」的第二滑已经接管了横向位移。
  bool get turnDrag => _turnDrag;

  /* ------------------------------- 内部状态 ------------------------------- */

  Simulation? _sim;
  double _simT = 0;
  bool _simVertical = false;

  bool _zoomed = false;
  bool _verticalCloses = false;
  bool _reverseX = false;
  bool _canPrev = false;
  bool _canNext = false;
  bool _canScrollV = false;
  double _edgeResistance = 1;
  double _axisDominance = 1;
  Size _viewport = Size.zero;
  Offset _startFocal = Offset.zero;

  /// 放大态边界二滑：起手时已顶边的那一侧，以及本手是否已经判过。
  int _edgeDir = 0;
  bool _edgeDecided = false;
  bool _turnDrag = false;

  /// 本手出现过第二根手指（捏合）。见 [end] 开头的守卫。
  ///
  /// **整手锁页**：只要这一手出现过第二根手指，直到所有手指离开屏幕都不许换页。
  /// 记号只在 [end] 收到 `pointerCount == 0`（整手真的结束）和 [flush] 两处清。
  bool _sawMultiPointer = false;

  /// 这一手还锁着（见过第二根手指、手指尚未全部离开）。
  ///
  /// 宿主在 `onScaleStart` 里据此认出「同一手的重开」：抬走一根手指后，剩下的
  /// 那根一移动 Flutter 就会再派发一次 `onStart`（`_reconfigure` 把状态放回
  /// accepted）。那次**不能**走 flush，否则锁被擦掉，剩下的手指照样能翻页。
  bool get handLocked => _sawMultiPointer;

  /* -------------------------------- 入口 --------------------------------- */

  /// 起手。[edgeDir] 由宿主算（+1 下一页 / −1 上一页 / 0 无）：只有放大态、
  /// 且这一手**起手时**已经顶在横向边界上，第二滑才有意义。
  void begin({
    required int pointerCount,
    required Offset focal,
    required Size viewport,
    required bool zoomed,
    double scale = 1,
    bool canTurnPrev = false,
    bool canTurnNext = false,
    int edgeDir = 0,
    bool verticalCloses = false,
    bool reverseX = false,
    bool canScrollV = false,
    double edgeResistance = 1,
    double axisDominance = 1,
  }) {
    // 上一段动画就地中断：页码增量留在 _committed 里，等宿主 flush 时取走，
    // 绝不在这里丢弃（丢了就等于「动画被打断 = 白滑一格」）。
    _sim = null;
    _simT = 0;
    _settled = false;
    _closeRequested = false;
    _canceled = false;
    phase = YmTurnPhase.dragging;
    axis = YmTurnAxis.none;
    drag = 0;
    closeDrag = 0;
    _turnDrag = false;
    _edgeDecided = false;
    _edgeDir = edgeDir;
    _zoomed = zoomed;
    _verticalCloses = verticalCloses;
    _reverseX = reverseX;
    _canPrev = canTurnPrev;
    _canNext = canTurnNext;
    _canScrollV = canScrollV;
    _edgeResistance = edgeResistance;
    _axisDominance = axisDominance;
    // 「或上」不是赋值：抬走一根手指后，剩下那根的下一次移动会触发新的
    // begin（Flutter 在同一物理手势里重派 onStart），记号不许被擦成 false。
    _sawMultiPointer = _sawMultiPointer || pointerCount > 1;
    _viewport = viewport;
    _startFocal = focal;
  }

  void update({
    required Offset focal,
    required Offset delta,
    required int pointerCount,
    double scale = 1,
  }) {
    _canceled = false;
    _settled = false;
    final w = _viewport.width;
    // 只要这一手出现过第二根手指，松手时就不许把它当成「单指甩动」判翻页/关闭：
    // 两指外扩的抬指速度轻松上千，而翻页只认速度不看位移。
    if (pointerCount > 1) _sawMultiPointer = true;

    // 半路变捏合：这一轮位移作废（翻页/关闭都放弃），交宿主去缩放。
    if (pointerCount > 1 && (drag != 0 || closeDrag != 0 || _turnDrag)) {
      drag = 0;
      closeDrag = 0;
      _turnDrag = false;
      _edgeDir = 0;
      _edgeDecided = false;
      axis = YmTurnAxis.none;
      _canceled = true;
      return;
    }

    // 放大态第二滑：整页跟着手指走，邻页从侧边推进来。
    if (_turnDrag) {
      final out = _outSign(_edgeDir);
      drag = out < 0
          ? (drag + delta.dx).clamp(-w, 0.0)
          : (drag + delta.dx).clamp(0.0, w);
      return;
    }

    if (pointerCount >= 2 || _zoomed) {
      // 只有「起手已在边界 + 单指 + 不是捏合」才判第二滑；
      // 判出不是朝外划，本手就作废（_edgeDir = 0），后续走平移。
      if (_zoomed &&
          _edgeDir != 0 &&
          !_edgeDecided &&
          pointerCount == 1 &&
          (scale - 1).abs() < 0.02) {
        final total = focal - _startFocal;
        if (total.distance > feel.axisLockPx) {
          _edgeDecided = true;
          final out = _outSign(_edgeDir);
          if (total.dx * out > 0 && total.dx.abs() > total.dy.abs()) {
            _turnDrag = true;
            axis = YmTurnAxis.horizontal;
            drag = out < 0
                ? total.dx.clamp(-w, 0.0)
                : total.dx.clamp(0.0, w);
            return;
          }
          _edgeDir = 0; // 这一手不是朝外划，本手不翻页
        }
      }
      return;
    }

    // 1x 单指：先按首段位移定轴，避免斜着拖时既翻页又滚动。
    // [axisDominance] 是「竖向要赢多少倍才算竖」：1 就是纯比大小（阅读器口径），
    // 调大以后斜划（45° 上下）仍按横向翻页，不会因为几像素抖动落进关闭/滚动。
    if (axis == YmTurnAxis.none) {
      final total = focal - _startFocal;
      if (total.distance > feel.axisLockPx) {
        final wantsVertical =
            total.dy.abs() > total.dx.abs() * _axisDominance;
        axis = wantsVertical && (_verticalCloses || _canScrollV)
            ? YmTurnAxis.vertical
            : YmTurnAxis.horizontal;
      }
    }
    if (axis == YmTurnAxis.vertical) {
      if (!_verticalCloses) return; // 纵向归宿主（长图滚动）
      // 下拉跟手、上推给阻力
      final dy = focal.dy - _startFocal.dy;
      closeDrag = dy > 0 ? dy : dy * 0.25;
      return;
    }
    if (axis == YmTurnAxis.horizontal) {
      // 增量累加 + 钳制（不是绝对差）：系数阻尼才不会产生「回拖一段图不动」的死区。
      // 阻尼按**本次位移方向**判边界，第一帧就生效——若按上一帧位移的符号判，
      // 首帧全速跟手、下一帧才缩回，看起来是一顿。
      var step = delta.dx;
      if (_edgeResistance < 1 && step != 0) {
        final nextOut = _outSign(1);
        final blocked = (step * nextOut > 0 && !_canNext) ||
            (-step * nextOut > 0 && !_canPrev);
        if (blocked) step *= _edgeResistance;
      }
      drag = (drag + step).clamp(-w, w);
    }
  }

  void end({required Offset velocity, required int pointerCount}) {
    _settled = false;
    _canceled = false;
    final w = _viewport.width;
    final threshold = w * feel.turnDistanceRatio;

    // 捏合（本手见过两指）松手：不判位移、也不判速度，位移与缩放全交宿主。
    // 否则从 1x 开始捏合时 [begin] 记下的 zoomed 快照是 false，会一路落到横向
    // 判定；位移为 0 但抬指速度上千，直接判成翻页。
    //
    // **整手锁页**：两根手指抬起有先后（两指捏合后快速抽手），慢的那根离屏前
    // 会先收到一次 `pointerCount == 1` 的 end，随后它的横向蹭动还会重新 begin。
    // 所以这里只有「手指全离开」（pointerCount == 0）才清记号；中途抬走一根时
    // 记号粘住，期间任何 end 都不判位移、不判速度、不换页。
    if (_sawMultiPointer) {
      if (pointerCount == 0) _sawMultiPointer = false;
      drag = 0;
      closeDrag = 0;
      _turnDrag = false;
      _edgeDir = 0;
      _edgeDecided = false;
      phase = YmTurnPhase.idle;
      axis = YmTurnAxis.none;
      return;
    }

    // 放大态第二滑的收尾：够阈值或朝外甩得够快就翻，否则弹回。
    if (_turnDrag) {
      final dir = _edgeDir;
      final out = _outSign(_edgeDir);
      final passed =
          drag * out >= threshold || velocity.dx * out > feel.turnVelocity;
      _turnDrag = false;
      _edgeDir = 0;
      _edgeDecided = false;
      if (passed && dir != 0 && _allowed(dir)) {
        _startTurn(dir, velocity.dx);
      } else {
        settleBack(velocity: velocity.dx);
      }
      return;
    }
    _edgeDir = 0;
    _edgeDecided = false;

    if (_zoomed) {
      // 放大态普通松手：缩放钳位与惯性归宿主。
      phase = YmTurnPhase.idle;
      axis = YmTurnAxis.none;
      return;
    }

    if (axis == YmTurnAxis.vertical) {
      if (!_verticalCloses) {
        phase = YmTurnPhase.idle;
        axis = YmTurnAxis.none;
        return;
      }
      final v = velocity.dy;
      if (closeDrag > _viewport.height * feel.closeDistanceRatio ||
          v > feel.closeVelocity) {
        _closeRequested = true;
        closeDrag = 0;
        phase = YmTurnPhase.idle;
        axis = YmTurnAxis.none;
        return;
      }
      _startSpring(vertical: true, target: 0, velocity: v);
      phase = YmTurnPhase.settling;
      return;
    }

    // 横向：位移过阈值或甩得够快就翻（未定轴也算——快甩只有速度没有位移）。
    final out = _outSign(1); // 朝「下一页」的屏幕方向
    final nextPassed =
        drag * out >= threshold || velocity.dx * out > feel.turnVelocity;
    final prevPassed =
        -drag * out >= threshold || -velocity.dx * out > feel.turnVelocity;
    if (nextPassed && _canNext) {
      _startTurn(1, velocity.dx);
      return;
    }
    if (prevPassed && _canPrev) {
      _startTurn(-1, velocity.dx);
      return;
    }
    settleBack(velocity: velocity.dx);
  }

  /// 宿主主动翻一页（点按分区、缩略条、页码滑杆）。[dir] 已由宿主 clamp 过。
  void turn({
    required int dir,
    required Size viewport,
    required bool reverseX,
    double velocity = 0,
  }) {
    _viewport = viewport;
    _reverseX = reverseX;
    _startTurn(dir, velocity);
  }

  /// 弹回原位（没过阈值）。速度照传，弹簧才接得住甩动。
  void settleBack({double velocity = 0}) {
    if (drag.abs() < 0.5 && velocity.abs() < 50) {
      drag = 0;
      phase = YmTurnPhase.idle;
      return;
    }
    _startSpring(vertical: false, target: 0, velocity: velocity);
    phase = YmTurnPhase.settling;
  }

  /// 推进弹簧。[dt] 是距上一帧的秒数。返回 true 表示这一帧落地。
  bool advance(double dt) {
    final sim = _sim;
    if (sim == null) return false;
    _simT += dt;
    final x = sim.x(_simT);
    if (_simVertical) {
      closeDrag = x;
    } else {
      drag = x;
    }
    if (!sim.isDone(_simT)) return false;
    _sim = null;
    if (_simVertical) {
      closeDrag = 0;
    } else {
      drag = 0;
    }
    phase = YmTurnPhase.idle;
    _settled = true;
    return true;
  }

  /// 结算：立刻停掉动画、位移归零。**页码增量保留**在 [committedDelta] 里，
  /// 由宿主的 flush 流程取走。
  void flush() {
    _sim = null;
    _simT = 0;
    drag = 0;
    closeDrag = 0;
    _turnDrag = false;
    _edgeDir = 0;
    _edgeDecided = false;
    _sawMultiPointer = false;
    axis = YmTurnAxis.none;
    phase = YmTurnPhase.idle;
    _settled = false;
  }

  /// 只把位移清零，不动进行中的动画与页码增量（图片重载这类旁路用）。
  void cancelDrag() {
    drag = 0;
    closeDrag = 0;
  }

  /// 换章 / 换图源：位移、动画、待落地页码全部作废。
  void reset() {
    flush();
    _committed = 0;
    _closeRequested = false;
    _canceled = false;
  }

  int takeCommitted() {
    final d = _committed;
    _committed = 0;
    return d;
  }

  bool takeCloseRequest() {
    final c = _closeRequested;
    _closeRequested = false;
    return c;
  }

  /* ------------------------------- 内部实现 ------------------------------- */

  /// 朝 [dir] 翻页时，当前图在屏幕上要去的方向（LTR 下一页往左为 −1）。
  double _outSign(int dir) {
    if (dir > 0) return _reverseX ? 1 : -1;
    return _reverseX ? -1 : 1;
  }

  bool _allowed(int dir) => dir > 0 ? _canNext : _canPrev;

  void _startTurn(int dir, double velocityX) {
    final out = _outSign(dir);
    // 「决定即提交」：页码差在这一刻写定，之后动画只做位移。
    _committed += dir;
    _startSpring(
      vertical: false,
      target: out * _viewport.width,
      velocity: out * velocityX.abs(),
    );
    phase = YmTurnPhase.turning;
    axis = YmTurnAxis.horizontal;
  }

  void _startSpring({
    required bool vertical,
    required double target,
    required double velocity,
  }) {
    final from = vertical ? closeDrag : drag;
    _simVertical = vertical;
    _simT = 0;
    _sim = SpringSimulation(feel.spring, from, target, velocity);
  }
}
