/// 阅读器 / 查看器共用的**几何**：基准矩形、单轴限位区间、位移钳制、锚点公式。
///
/// 基准矩形、限位区间、位移钳制、双击与捏合共用的锚点公式都在这一个文件里，
/// 两个宿主不再各存一份，改动只落一处。
///
/// 语义差异仍然各自保留：[YmFitPolicy.fitWidth] 只给漫画阅读器用，
/// 查看器一律 [YmFitPolicy.contain]。
library;

import 'dart:math' as math;
import 'dart:ui';

/// 内容在 scale=1 时怎么铺进视口。
enum YmFitPolicy {
  /// 等比装进视口并居中（查看器与漫画默认）。
  contain,

  /// 铺满视口宽度、纵向可以超出（漫画「适应宽度」长图模式）。
  fitWidth,
}

/// 图片在 scale=1 时的显示矩形（相对视口左上角）。
class YmBaseRect {
  const YmBaseRect(this.w, this.h, this.left, this.top);

  final double w;
  final double h;
  final double left;
  final double top;
}

/// 基准矩形。[natural] 是原图宽高；没解出来（或异常值）先按视口算——
/// 那时 offset 反正居中为 0，先给个不越界的基准就行。
YmBaseRect ymBaseRect(
  Size? natural,
  Size viewport, {
  YmFitPolicy policy = YmFitPolicy.contain,
}) {
  if (natural == null || natural.width <= 0) {
    return YmBaseRect(viewport.width, viewport.height, 0, 0);
  }
  if (policy == YmFitPolicy.fitWidth) {
    final h = viewport.width * natural.height / natural.width;
    return YmBaseRect(
      viewport.width,
      h,
      0,
      h >= viewport.height ? 0 : (viewport.height - h) / 2,
    );
  }
  final k = math.min(
    viewport.width / natural.width,
    viewport.height / natural.height,
  );
  final w = natural.width * k;
  final h = natural.height * k;
  return YmBaseRect(
    w,
    h,
    (viewport.width - w) / 2,
    (viewport.height - h) / 2,
  );
}

/// 单轴 offset 允许区间：缩放后内容比视口小就居中（上下界相同），
/// 否则**图片边缘贴住屏幕边缘**（按视口对称区间放会让图边飘离屏幕边）。
(double, double) ymOffsetRange(
  double viewport,
  double base,
  double origin,
  double s,
) {
  final scaled = base * s;
  final c = viewport / 2;
  if (scaled <= viewport + 0.5) {
    final centered = (viewport - scaled) / 2 - origin * s - c * (1 - s);
    return (centered, centered);
  }
  final hi = -origin * s - c * (1 - s);
  final lo = viewport - scaled - origin * s - c * (1 - s);
  return (lo, hi);
}

/// 把 offset 两轴分别钳进 [ymOffsetRange]。
Offset ymClampOffset(Offset v, Size viewport, YmBaseRect base, double s) {
  final rx = ymOffsetRange(viewport.width, base.w, base.left, s);
  final ry = ymOffsetRange(viewport.height, base.h, base.top, s);
  return Offset(
    v.dx.clamp(rx.$1, rx.$2),
    v.dy.clamp(ry.$1, ry.$2),
  );
}

/// 缩放锚点：**手指（或击点）下面的内容点保持不动**。
///
/// `viewport(p) = s·(p − c) + c + offset`，对 offset 求解时中心 c 不能消掉，
/// 少了 `−c(1 − ratio)` 项会让锚点漂半个屏幕（只有捏合会歪，单指平移 ratio=1
/// 时该项为零）。双击与捏合共用这一份：双击时 `startFocal == focal`，
/// 代入即得 `off1 = off0 − (tap − c − off0)·(s1 − s0)/s0`。
///
/// 返回值**未钳制**，调用方按目标倍率 [toScale] 再 [ymClampOffset]。
Offset ymAnchorOffset({
  required Offset startFocal,
  required Offset focal,
  required Size viewport,
  required Offset offset0,
  required double fromScale,
  required double toScale,
}) {
  if (fromScale <= 0) return offset0;
  final ratio = toScale / fromScale;
  final c = viewport.center(Offset.zero);
  return focal - (startFocal - c - offset0) * ratio - c;
}
