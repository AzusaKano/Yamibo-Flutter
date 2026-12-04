import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';

import '../../data/cache/ym_cache_store.dart' show YmCache;
import '../../design/gesture/ym_reader_geometry.dart';
import '../../design/gesture/ym_turn_feel.dart';
import '../../design/gesture/ym_turn_machine.dart';
import '../../design/pressable.dart';
import '../../design/system_ui.dart' show setReaderImmersive;
import '../../design/tokens.dart';
import '../../design/widgets/forum/forum_image.dart';
import '../../design/widgets/glyph.dart' show YmCloseGlyph;
import '../../design/widgets/hscroll_fade.dart';
import '../../design/ym_route.dart';

/// 打开 H 图片查看器。[images] 是「同帖多图」序列（页面层按楼层顺序收平），
/// [initial] 是被点那张的下标。空序列不打开。
Future<void> openForumImageViewer(
  BuildContext context,
  List<String> images, {
  int initial = 0,
}) async {
  if (images.isEmpty) return;
  // 模态路由（全工程唯一例外）：淡入 + 缩放 0.92→1，「收起浮层」语义，
  // 不吃预测式返回；下滑关闭手势不受影响（2026-11 第六期拍板）。
  await Navigator.of(context).push(ymModalRoute(
    ForumImageViewer(images: images, initial: initial),
  ));
}

/// H 图片查看器（拆件表 H-01：复刻能力不复刻 UI；外观自绘，草稿 H 屏）。
///
/// 手势与漫画阅读器同源：位移/阈值/弹簧/几何全部走 `design/gesture/` 公共件
/// （`ym_turn_machine` 状态机、`ym_turn_feel` 参数、`ym_reader_geometry` 几何），
/// 语义仍各按各的产品口径：
/// - 双击：1x ↔ 2x，击点不动（锚点公式 `ymAnchorOffset`）；
/// - 双指捏合 1–4x；放大后单指平移，**松手带平台滚动物理惯性**（0.1.22 补：
///   照搬阅读器 `_startPanInertia` 的 FixedScrollMetrics 方案，撞到边界那轴清零）；
/// - 放大后**顶到边 → 松开 → 再滑**可翻页（2026-12 补，阅读器同款二段式）；
/// - 1x 单指：先按首段位移定轴 —— 横划左右换图（同帖多图连看），
///   竖划下滑关闭（拖过阈值或甩够快才关，否则弹回）；
/// - **单击切换沉浸**（0.1.22 补，与漫画阅读器同款）：工具栏滑出滑入 +
///   系统栏联动隐藏；双击缩放不受影响（两次 onTapUp 相互抵消）。
/// - 图片加载只走 [YmForumImage]（自带论坛侧 Referer，附件图缺了会被拒 —— 回归口径）。
///
/// 翻页是「**决定即提交**」：松手判定翻页的那一刻 `_index` 就改了，转场动画
/// 只负责把位移滑完。若把页码推迟到动画收尾再提交，转场一旦被新手势打断就
/// 永不提交；连滑时还会积压多个收尾回调，在同一帧一起触发。
///
/// 布局是「舞台全屏 + 顶栏/缩略条浮层」（漫画阅读器同构）：舞台内容 ClipRect
/// 裁剪——放大后的图**画不进顶栏/缩略条**（0.1.22 修：之前放大平移直接糊在按钮上）。
/// 深底舞台本身就是图片查看场景的一部分（草稿 `yf-viewer` 的 `--text` 深底），
/// 顶栏计数 small12·w700 白 72%，缩略条 44px（草稿 `yf-thumb`，圆角 8 / 未选中 45%）。
class ForumImageViewer extends StatefulWidget {
  const ForumImageViewer({super.key, required this.images, this.initial = 0});

  final List<String> images;
  final int initial;

  @override
  State<ForumImageViewer> createState() => ForumImageViewerState();
}

/// 查看器状态。公开只是为了测试能拿到 [debugIndex] / [debugDrag] 这类探针，
/// 业务上没有外部入口。
class ForumImageViewerState extends State<ForumImageViewer>
    with TickerProviderStateMixin {
  late int _index = widget.initial.clamp(0, widget.images.length - 1);

  /// 工具栏显隐（单击切换；收起时系统栏一起进沉浸）。
  bool _chrome = true;

  /* ------------------------------- 缩放舞台 ------------------------------ */

  double _scale = 1;
  Offset _offset = Offset.zero;
  bool get _zoomed => _scale > 1.01;

  // 各图原图宽高（订阅解码流拿的，漫画阅读器 `_natural` 同款）。
  // 限位基准是「图片在 scale=1 的显示矩形」——放大后图片边缘必须贴住屏幕边，
  // 不能按视口对称区间放（0.1.22 真机反馈：视口基准下图边会飘离屏幕边）。
  final Map<String, Size> _natural = <String, Size>{};

  // 手势进行中的起点（与阅读器 `_onScaleStart` 同名同义）
  double _startScale = 1;
  Offset _startOffset = Offset.zero;
  Offset _startFocal = Offset.zero;

  /// 最近一次 update 看到的指针数（阅读器同名）。松手判定惯性要用它：
  /// `ScaleEndDetails.velocity` 取的是**刚抬起那根手指**的速度，两指外扩时
  /// 轻松上千 px/s —— 捏合结束若照单全收，图会被甩出去一段。
  int _lastPointers = 1;

  /* ---------------------------- 翻页机械（公共件） ------------------------- */

  // 位移、定轴、阈值判定、弹簧、边界二滑全在状态机里；本文件只读它的输出。
  final YmTurnMachine _turner = YmTurnMachine(feel: YmTurnFeel.viewer);

  // 弹簧由状态机自持（纯计算），这里只负责按帧喂 dt。
  late final Ticker _turnTicker;
  Duration _turnElapsed = Duration.zero;

  /// 决定翻页那一刻，新的一张落在**旧坐标系**里的位置（= ±舞台宽）。
  /// 页码已经提前改了，视觉靠它把新图接回原位；弹簧落地即清零。
  double _carryDx = 0;

  /// 舞台尺寸（缩略条跳图要用，build 时顺手记下）。
  Size _stageSize = Size.zero;

  /* ------------------------- 放大后平移惯性（阅读器同款） ------------------ */

  // 单指惯性直接接 Flutter 的平台滚动物理：每轴把 offset 允许区间换算成
  // [0, span] 的 scroll 坐标记账，每帧映射回来；撞到边界的那条轴就地清零。
  Ticker? _panTicker;
  Simulation? _panX;
  Simulation? _panY;
  double _panFixedX = 0;
  double _panFixedY = 0;
  Offset _panLo = Offset.zero; // 各轴 offset 下界
  Offset _panSpan = Offset.zero; // 各轴可平移长度
  Size? _panSize;

  /* -------------------------- 双击缩放动画（具名监听） -------------------- */

  // 构造时注册一次、dispose 注销。用匿名闭包注册的监听器在 `stop()` 之后仍会
  // 被调用，会跟着跑到下一段动画里，所以这里固定用具名回调。
  late final AnimationController _zoomCtrl = AnimationController(
    vsync: this,
    duration: _turner.feel.zoomAnimDuration,
  );
  double _zoomFromScale = 1;
  Offset _zoomFromOffset = Offset.zero;
  double _zoomToScale = 1;
  Offset _zoomToOffset = Offset.zero;

  @override
  void initState() {
    super.initState();
    _turnTicker = createTicker(_onTurnFrame);
    _zoomCtrl.addListener(_onZoomTick);
    setReaderImmersive(false); // 进查看器先保证系统栏在
  }

  @override
  void dispose() {
    setReaderImmersive(false); // 离开查看器恢复系统栏
    _stopPanInertia();
    _panTicker?.dispose();
    _turnTicker.dispose();
    _zoomCtrl.removeListener(_onZoomTick);
    _zoomCtrl.dispose();
    super.dispose();
  }

  /// 工具栏显隐与系统栏联动：收起时进入沉浸全屏（与漫画阅读器 `_setChrome` 同款）。
  void _setChrome(bool value) {
    if (_chrome == value) return;
    setState(() => _chrome = value);
    setReaderImmersive(!value);
  }

  /* --------------------------------- 几何 -------------------------------- */

  /// 当前图在 scale=1 的显示矩形（contain + 居中，公共件 `ymBaseRect`）；
  /// 原图尺寸没解出来前先按视口（offset 反正居中为 0）。
  YmBaseRect _baseRect(String url, Size size) => ymBaseRect(_natural[url], size);

  Offset _clampOffset(Offset v, Size size, double s) =>
      ymClampOffset(v, size, _baseRect(_currentUrl, size), s);

  /// 放大态起手时图片是否已顶在横向边界上；返回这一手朝外能翻的页。
  int _edgeTurnDir(Size size) {
    if (!_zoomed) return 0;
    final base = _baseRect(_currentUrl, size);
    final rx = ymOffsetRange(size.width, base.w, base.left, _scale);
    if (rx.$2 - rx.$1 <= 0.5) return 0;
    const eps = 0.5;
    if (_offset.dx <= rx.$1 + eps) {
      // 看到图片右边缘：继续往左 = 下一页
      return _index < widget.images.length - 1 ? 1 : 0;
    }
    if (_offset.dx >= rx.$2 - eps) {
      return _index > 0 ? -1 : 0;
    }
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final images = widget.images;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF1C1C1E),
        body: Stack(
          fit: StackFit.expand,
          children: [
            // 舞台全屏 + 内容裁剪：放大后的图画不进顶栏/缩略条（0.1.22 修）
            Positioned.fill(
              child: LayoutBuilder(
                builder: (context, box) => ClipRect(
                  // 起手死区走默认 panSlop（2×18 = 36 逻辑像素，≈8mm）：
                  // 与漫画阅读器同档。第 2 期曾按「阅读器是 18」的错误注释收到 18，
                  // 2026-12-04 用户拍板退回默认 36，不再在这里覆盖指针手势参数。
                  child: _stage(box.biggest, images),
                ),
              ),
            ),
            // 顶栏浮层（草稿 `yf-viewer-top`）
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: IgnorePointer(
                ignoring: !_chrome,
                child: AnimatedSlide(
                  offset: _chrome ? Offset.zero : const Offset(0, -1),
                  duration: YmMotion.screen,
                  curve: YmMotion.screenCurve,
                  child: AnimatedOpacity(
                    opacity: _chrome ? 1 : 0,
                    duration: YmMotion.screen,
                    child: _TopBar(
                      index: _index,
                      total: images.length,
                      onClose: () => Navigator.of(context).pop(),
                    ),
                  ),
                ),
              ),
            ),
            // 底部缩略条浮层（草稿 `yf-thumbs`）
            if (images.length > 1)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(
                  ignoring: !_chrome,
                  child: AnimatedSlide(
                    offset: _chrome ? Offset.zero : const Offset(0, 1),
                    duration: YmMotion.screen,
                    curve: YmMotion.screenCurve,
                    child: AnimatedOpacity(
                      opacity: _chrome ? 1 : 0,
                      duration: YmMotion.screen,
                      child: _Thumbs(
                        images: images,
                        index: _index,
                        onPick: (i, size) => _goTo(i, size),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /* ------------------------------- 舞台手势 ------------------------------ */

  Widget _stage(Size size, List<String> images) {
    _stageSize = size;
    final current = images[_index];
    // 位移坐标系是「起手那一格」的：决定翻页后页码提前改了，补上 _carryDx
    // 才是当前图真正的屏幕位移。没在换图时 _carryDx 恒为 0。
    final dx = _turner.drag + _carryDx;
    final closeDy = _turner.closeDrag;
    // 另一张（拖拽时是从侧边推进来的邻图，换图中是正在离开的那张）
    final int? side = _carryDx != 0
        ? (_carryDx > 0 ? -1 : 1)
        : (dx > 0 ? -1 : (dx < 0 ? 1 : null));
    final int otherIndex = side == null ? -1 : _index + side;
    final String other =
        otherIndex >= 0 && otherIndex < images.length ? images[otherIndex] : '';
    final double otherLeft = dx + (side ?? 1) * size.width;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _stopPanInertia(),
      onTapUp: (_) => _setChrome(!_chrome),
      onDoubleTapDown: (d) => _onDoubleTapDown(d, size),
      onDoubleTap: () {},
      onScaleStart: (d) => _onScaleStart(d, size),
      onScaleUpdate: (d) => _onScaleUpdate(d, size),
      onScaleEnd: (d) => _onScaleEnd(d, size),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (other.isNotEmpty)
            Positioned(
              left: otherLeft,
              top: 0,
              bottom: 0,
              width: size.width,
              child: YmForumImage(
                url: other,
                fit: BoxFit.contain,
              ),
            ),
          Transform.translate(
            offset: Offset(dx + _offset.dx, _offset.dy + closeDy),
            child: Transform.scale(
              scale: _scale,
              child: Opacity(
                opacity: _fade(size.height),
                child: _ViewerImage(
                  url: current,
                  onDecoded: (sz) {
                    if (_natural[current] == sz) return;
                    setState(() {
                      _natural[current] = sz;
                      // 原图尺寸到货，限位基准变了：就地钳一次
                      _offset = _clampOffset(_offset, size, _scale);
                    });
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String get _currentUrl => widget.images[_index];

  /// 下滑关闭时正片淡出（草稿没有此细节：位移越大越透明，保底 0.35）。
  double _fade(double stageHeight) =>
      (1 - _turner.closeDrag.abs() / (stageHeight * 0.9)).clamp(0.35, 1.0);

  void _resetZoom() {
    _scale = 1;
    _offset = Offset.zero;
  }

  /* ------------------------------ 状态机接线 ------------------------------ */

  /// 结算进行中的一格：位移归零、页码增量就地落地（查看器是决定即提交，
  /// 正常恒为 0，留着兜「宿主忘了先 flush」）。四个入口都要先走它。
  void _flushTurn() {
    final stale = _turner.takeCommitted();
    final wasAnimating = _turner.animating;
    _turner.flush();
    _turnElapsed = Duration.zero;
    if (_turnTicker.isActive) _turnTicker.stop();
    _carryDx = 0;
    if (!mounted) return;
    if (stale != 0) {
      setState(() {
        _index = (_index + stale).clamp(0, widget.images.length - 1);
      });
    } else if (wasAnimating) {
      // 位移被清零了，得重画一次，否则树上还挂着旧的平移量
      setState(() {});
    }
  }

  /// 决定即提交：页码立刻落地，之后动画只做位移。
  void _applyCommitted() {
    final delta = _turner.takeCommitted();
    if (delta == 0) return;
    setState(() {
      _index = (_index + delta).clamp(0, widget.images.length - 1);
      _resetZoom();
    });
    // LTR：下一页（+1）从右边进来，所以新图在旧坐标系里偏 +w。
    _carryDx = delta * _stageSize.width;
  }

  void _runTurnTicker() {
    if (_turnTicker.isActive) return;
    _turnElapsed = Duration.zero;
    _turnTicker.start();
  }

  void _onTurnFrame(Duration elapsed) {
    final dt = (elapsed - _turnElapsed).inMicroseconds /
        Duration.microsecondsPerSecond;
    _turnElapsed = elapsed;
    final done = _turner.advance(dt);
    if (done) {
      _carryDx = 0;
      _turnTicker.stop();
    }
    setState(() {});
  }

  void _onZoomTick() {
    final t = Curves.easeOutCubic.transform(_zoomCtrl.value);
    setState(() {
      _scale = _lerp(_zoomFromScale, _zoomToScale, t);
      _offset = Offset.lerp(_zoomFromOffset, _zoomToOffset, t)!;
    });
  }

  /// 过缩回弹：从当前倍率平滑回 [YmTurnFeel.zoomMin]。
  /// 直接复用双击缩放那套（同一控制器、同一 easeOutCubic、同一 220ms）。
  void _returnFromOvershrink(Size size) {
    final off0 = _offset;
    _zoomFromScale = _scale;
    _zoomFromOffset = off0;
    _zoomToScale = _turner.feel.zoomMin;
    _zoomToOffset = _clampOffset(off0, size, _turner.feel.zoomMin);
    _zoomCtrl.forward(from: 0);
  }

  /* ------------------------------- 手势入口 ------------------------------ */

  void _onDoubleTapDown(TapDownDetails d, Size size) {
    _zoomCtrl.stop();
    _stopPanInertia();
    _flushTurn();
    final target = _zoomed ? _turner.feel.zoomMin : _turner.feel.doubleTapZoom;
    final s0 = _scale;
    final off0 = _clampOffset(_offset, size, s0);
    final off1 = ymAnchorOffset(
      startFocal: d.localPosition,
      focal: d.localPosition,
      viewport: size,
      offset0: off0,
      fromScale: s0,
      toScale: target,
    );
    _zoomFromScale = s0;
    _zoomFromOffset = off0;
    _zoomToScale = target;
    _zoomToOffset = _clampOffset(off1, size, target);
    _zoomCtrl.forward(from: 0);
  }

  void _onScaleStart(ScaleStartDetails d, Size size) {
    _zoomCtrl.stop();
    _stopPanInertia();
    // 抬走一根手指后，剩下那根一移动 Flutter 会再派发一次 onStart（同一物理
    // 手势里）。那一手不能 flush：flush 会擦掉「整手锁页」的记号，剩下的手指
    // 就能把这一手划成翻页。位移在锁住时已被状态机清零，跳过 flush 不会留残影。
    if (!_turner.handLocked) _flushTurn();
    _lastPointers = d.pointerCount;
    _startScale = _scale;
    _startOffset = _clampOffset(_offset, size, _scale);
    _offset = _startOffset;
    _startFocal = d.localFocalPoint;
    _turner.begin(
      pointerCount: d.pointerCount,
      focal: d.localFocalPoint,
      viewport: size,
      zoomed: _zoomed,
      scale: _scale,
      canTurnPrev: _index > 0,
      canTurnNext: _index < widget.images.length - 1,
      edgeDir: _edgeTurnDir(size),
      verticalCloses: true,
      edgeResistance: _turner.feel.blockedTurnResistance,
      axisDominance: _turner.feel.verticalAxisDominance,
    );
  }

  void _onScaleUpdate(ScaleUpdateDetails d, Size size) {
    _lastPointers = d.pointerCount;
    _turner.update(
      focal: d.localFocalPoint,
      delta: d.focalPointDelta,
      pointerCount: d.pointerCount,
      scale: d.scale,
    );
    // 半路变捏合 / 放大态第二滑：位移归状态机，本帧不做缩放
    if (_turner.canceled || _turner.turnDrag) {
      setState(() {});
      return;
    }
    if (d.pointerCount >= 2 || _zoomed) {
      // 放大态单指 = 平移；两指 = 捏合缩放（锚点公式与双击共用一份）
      final feel = _turner.feel;
      // 两指才是捏合；单指（放大态平移、或捏合后剩下那根）倍率不动
      final raw = d.pointerCount >= 2 ? _startScale * d.scale : _startScale;
      // 过缩：越过 zoomMin 的那一段按 overshrinkResistance 打折（越缩越沉），
      // 下限 overshrinkMin —— 手指继续内收时画面还肯动一点，手就摸得到边界，
      // 不会因为「完全没反应」再加力。松手在 _onScaleEnd 里平滑回 zoomMin。
      final next = (raw < feel.zoomMin
              ? feel.zoomMin - (feel.zoomMin - raw) * feel.overshrinkResistance
              : raw)
          .clamp(feel.overshrinkMin, feel.zoomMax);
      final offset = ymAnchorOffset(
        startFocal: _startFocal,
        focal: d.localFocalPoint,
        viewport: size,
        offset0: _startOffset,
        fromScale: _startScale,
        toScale: next,
      );
      setState(() {
        _scale = next;
        _offset = _clampOffset(offset, size, next);
      });
      return;
    }
    setState(() {}); // 横划换图 / 竖划关闭的位移都在状态机里
  }

  void _onScaleEnd(ScaleEndDetails d, Size size) {
    final pointers = d.pointerCount;
    final dragBefore = _turner.drag;
    _turner.end(velocity: d.velocity.pixelsPerSecond, pointerCount: pointers);
    if (_turner.takeCloseRequest()) {
      Navigator.of(context).pop();
      return;
    }
    if (_turner.phase == YmTurnPhase.turning) {
      _applyCommitted();
      _runTurnTicker();
      return;
    }
    if (_turner.phase == YmTurnPhase.settling) {
      _runTurnTicker();
      return;
    }
    // 过缩松手：缩到 1x 以下就平滑回 1x —— 复用双击那套控制器与插值字段
    // （_zoomFromScale/_zoomToScale + easeOutCubic + 220ms），不另起一套动画，
    // 也不做过冲。不按「手指全抬完」判：抬手后剩下那根如果一动不动，Flutter
    // 不会再派发第二次 onEnd（`_reconfigure` 只在 started 时派发），等它等于
    // 永不回弹。所以任何一次 end 只要倍率还在 1x 以下就起回弹；手指继续动的话
    // 下一次 onScaleStart 会把动画停掉，倍率就地接管。
    if (!_zoomed && _scale < _turner.feel.zoomMin) {
      _returnFromOvershrink(size);
      return;
    }
    // 放大态松手：低于 1.05 收回 1x，否则钳住位移；单指拖动松手接惯性
    if (_zoomed) {
      setState(() {
        if (_scale < _turner.feel.collapseBelow) {
          _scale = _turner.feel.zoomMin;
        }
        _offset = _clampOffset(_offset, size, _scale);
      });
      // 只有全程单指的平移才接惯性：捏合松手时 `d.velocity` 是那根手指自己的
      // 速度（两指外扩上千），拿它去甩图就是"松手后图自己飘一段"。
      if (pointers <= 1 && _lastPointers <= 1) _startPanInertia(d, size);
    }
    // 整手锁页在 end 里把位移就地清零：没有弹簧也没有惯性接力时没人重绘，
    // 图就停在半格上（页码与状态都对，只是这一帧没画）。补一次重绘。
    if (_turner.drag != dragBefore) setState(() {});
  }

  /* --------------------------- 放大后平移惯性 ---------------------------- */

  void _startPanInertia(ScaleEndDetails d, Size size) {
    _stopPanInertia();
    final physics = ScrollConfiguration.of(context).getScrollPhysics(context);
    final v = d.velocity.pixelsPerSecond;
    if (v.distance < physics.minFlingVelocity) return;

    final base = _baseRect(_currentUrl, size);
    final rx = ymOffsetRange(size.width, base.w, base.left, _scale);
    final ry = ymOffsetRange(size.height, base.h, base.top, _scale);
    final off = _clampOffset(_offset, size, _scale);
    _panLo = Offset(rx.$1, ry.$1);
    _panSpan = Offset(rx.$2 - rx.$1, ry.$2 - ry.$1);
    // offset → scroll 坐标（0 = 该轴下界）
    _panFixedX = off.dx - _panLo.dx;
    _panFixedY = off.dy - _panLo.dy;

    ScrollMetrics metricsFor(
      double pixels,
      double max,
      double viewport,
      AxisDirection dir,
    ) =>
        FixedScrollMetrics(
          minScrollExtent: 0,
          maxScrollExtent: max,
          pixels: pixels,
          viewportDimension: viewport,
          axisDirection: dir,
          devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
        );

    // 每条轴各要一条平台曲线；速度为 0 或该轴没有位移空间时不跑。
    _panX = (v.dx.abs() < 1 || _panSpan.dx <= 0.5)
        ? null
        : physics.createBallisticSimulation(
            metricsFor(_panFixedX, _panSpan.dx, size.width, AxisDirection.right),
            v.dx,
          );
    _panY = (v.dy.abs() < 1 || _panSpan.dy <= 0.5)
        ? null
        : physics.createBallisticSimulation(
            metricsFor(_panFixedY, _panSpan.dy, size.height, AxisDirection.down),
            v.dy,
          );
    if (_panX == null && _panY == null) return;
    _panSize = size;
    (_panTicker ??= createTicker(_onPanTick)).start();
  }

  void _onPanTick(Duration elapsed) {
    final size = _panSize;
    if (size == null) return;
    final t = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
    final raw = Offset(
      (_panX?.x(t) ?? _panFixedX) + _panLo.dx,
      (_panY?.x(t) ?? _panFixedY) + _panLo.dy,
    );
    // 滚动曲线不知道图片边界（原生里由 ScrollPosition 钳位），
    // 这里照做：撞到图边的那条轴就地清零，另一条轴继续滑完。
    final next = _clampOffset(raw, size, _scale);
    if ((next.dx - raw.dx).abs() > 0.25) {
      _panX = null;
      _panFixedX = next.dx - _panLo.dx;
    }
    if ((next.dy - raw.dy).abs() > 0.25) {
      _panY = null;
      _panFixedY = next.dy - _panLo.dy;
    }
    setState(() => _offset = next);
    final done = (_panX == null || _panX!.isDone(t)) &&
        (_panY == null || _panY!.isDone(t));
    if (done) _stopPanInertia();
  }

  void _stopPanInertia() {
    _panTicker?.stop();
    _panX = null;
    _panY = null;
  }

  /// 缩略条跳图：相邻图走一次滑行；远跳直接落位（不做跨页假动画）。
  void _goTo(int i, Size size) {
    if (i == _index) return;
    _flushTurn();
    final delta = i - _index;
    if (delta.abs() != 1) {
      setState(() {
        _index = i;
        _resetZoom();
      });
      return;
    }
    _turner.turn(dir: delta, viewport: size, reverseX: false);
    _applyCommitted();
    _runTurnTicker();
  }

  double _lerp(double a, double b, double t) => a + (b - a) * t;

  /* -------------------------------- 测试探针 ------------------------------ */

  /// 当前页下标（测试用；业务里只读 `_index`）。
  @visibleForTesting
  int get debugIndex => _index;

  /// 当前翻页位移（测试用：首帧阻尼、二段式都用它量）。
  @visibleForTesting
  double get debugDrag => _turner.drag;

  @visibleForTesting
  YmTurnPhase get debugPhase => _turner.phase;

  /// 当前缩放倍率（测试用）。
  @visibleForTesting
  double get debugScale => _scale;

  /// 当前放大态平移量（测试用：量松手后会不会自己再漂一段）。
  @visibleForTesting
  Offset get debugOffset => _offset;
}

/// 顶栏：左关右计数（草稿 `yf-viewer-x`；34 圆按触控红线升到 42，拆件表 V-8）。
/// 背后衬一层向下渐隐的黑纱（0.1.22 补：白图上白计数会没影）。
class _TopBar extends StatelessWidget {
  const _TopBar({required this.index, required this.total, required this.onClose});

  final int index;
  final int total;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x99000000), Color(0x00000000)],
        ),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(14, 16 + MediaQuery.paddingOf(context).top, 14, 10),
        child: Row(
          children: [
            // 关闭钮：白 14% 圆底 + 资产标准叉（YmCloseGlyph，SlateCloseButton
            // 同规格 26 盒/线宽 2；0.1.22 前是自造旋转条，非资产口径）
            YmPressable(
              kind: YmPressKind.neutral,
              baseColor: Colors.white.withValues(alpha: 0.14),
              pressedColor: Colors.white.withValues(alpha: 0.28),
              radius: BorderRadius.circular(21),
              onTap: onClose,
              child: SizedBox(
                width: 42,
                height: 42,
                child: Center(
                  child: YmCloseGlyph(size: 26, color: Colors.white),
                ),
              ),
            ),
            const Spacer(),
            Text(
              '${index + 1} / $total',
              style: TextStyle(
                fontSize: YmFont.small12,
                fontWeight: FontWeight.w700,
                color: Colors.white.withValues(alpha: 0.72),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 底部缩略条（草稿 `yf-thumbs`：44px、圆角 8、未选中 45%、选中白描边）。
/// 背后衬一层向上渐隐的黑纱（0.1.22 补：图上浮层要有衬底才看得清）。
class _Thumbs extends StatelessWidget {
  const _Thumbs({required this.images, required this.index, required this.onPick});

  final List<String> images;
  final int index;
  final void Function(int i, Size size) onPick;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xB3000000), Color(0x00000000)],
        ),
      ),
      child: YmHScrollFade(
        // 渐隐端实色跟查看器深底走（默认取页面底 bg，在深底上是白的，会穿帮）
        color: const Color(0xFF1C1C1E),
        padding: EdgeInsets.fromLTRB(14, 18, 14, 10 + MediaQuery.paddingOf(context).bottom),
        focusIndex: index,
        // 首开就定位：从第 18 张图打开时胶卷必须直接滚到那张（0.1.22 真机反馈）
        focusOnMount: true,
        children: [
          for (var i = 0; i < images.length; i++)
            _Thumb(
              index: i,
              url: images[i],
              active: i == index,
              onTap: () => onPick(i, MediaQuery.sizeOf(context)),
            ),
        ],
      ),
    );
  }
}

/// 订阅图片解码流拿原始宽高（漫画阅读器 `_ReaderImage` 的论坛版）。
/// Provider 与 [YmForumImage] 同 url 同头 = 同一条缓存流，不吃双份流量；
/// 渲染本体仍是 YmForumImage（Referer/Cookie/失败占位全走它的口径）。
class _ViewerImage extends StatefulWidget {
  const _ViewerImage({required this.url, required this.onDecoded});

  final String url;
  final void Function(Size) onDecoded;

  @override
  State<_ViewerImage> createState() => _ViewerImageState();
}

class _ViewerImageState extends State<_ViewerImage> {
  ImageStream? _stream;
  ImageStreamListener? _listener;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolveSize();
  }

  @override
  void didUpdateWidget(covariant _ViewerImage old) {
    super.didUpdateWidget(old);
    _resolveSize();
  }

  void _resolveSize() {
    // 与 [YmForumImage] 同一条图源：本机有就用量本地文件（离线保存过的帖子
    // 断网也能看大图并量到原图尺寸），没有才走网络。两处一起改，否则
    // 尺寸订阅与实际渲染会吃两份图（漫画阅读器踩过同一个坑）。
    final local = YmCache.instance.peekForumImageFile(widget.url);
    final provider = local != null
        ? FileImage(local) as ImageProvider<Object>
        : NetworkImage(widget.url, headers: forumImageHeaders());
    final stream = provider.resolve(createLocalImageConfiguration(context));
    if (identical(stream, _stream)) return;
    final oldStream = _stream;
    final oldListener = _listener;
    if (oldStream != null && oldListener != null) {
      oldStream.removeListener(oldListener);
    }
    _stream = stream;
    final listener = ImageStreamListener(
      (info, _) {
        final img = info.image;
        widget.onDecoded(Size(img.width.toDouble(), img.height.toDouble()));
      },
      // 加载失败只影响「量不到原图尺寸」（限位退视口基准），别把异常抛出去——
      // 失败日志由 YmForumImage 的 errorBuilder 记，这里吞掉不重复
      onError: (Object error, StackTrace? stackTrace) {},
    );
    _listener = listener;
    stream.addListener(listener);
  }

  @override
  void dispose() {
    final s = _stream;
    final l = _listener;
    if (s != null && l != null) s.removeListener(l);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return YmForumImage(url: widget.url, fit: BoxFit.contain);
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({
    required this.index,
    required this.url,
    required this.active,
    required this.onTap,
  });

  final int index;
  final String url;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final child = ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: YmForumImage(url: url, width: 44, height: 44, fit: BoxFit.cover),
    );
    return YmPressable(
      kind: YmPressKind.dim,
      dimOpacity: 0.6,
      radius: BorderRadius.circular(8),
      semanticLabel: '第${index + 1}张缩略图',
      onTap: onTap,
      child: Opacity(
        opacity: active ? 1 : 0.45,
        child: active
            ? Container(
                padding: const EdgeInsets.all(1.5),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(9.5),
                  border: Border.all(color: Colors.white, width: 1.5),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: YmForumImage(url: url, width: 41, height: 41, fit: BoxFit.cover),
                ),
              )
            : child,
      ),
    );
  }
}
