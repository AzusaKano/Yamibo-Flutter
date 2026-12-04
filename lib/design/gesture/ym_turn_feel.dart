import 'package:flutter/physics.dart';

/// 翻页 / 缩放 / 关闭共用的**手感参数**（纯数据，不持任何宿主环境）。
///
/// 两个宿主（图片查看器 `pages/forum/forum_image_viewer.dart`、漫画阅读器
/// `pages/manga_reader_page.dart`）共用这一套数字：宿主只引用这里的字段，
/// 或在调用点覆盖单个字段，不另存一份字面量。
///
/// 取值口径：查看器翻页阈值与阅读器统一为 0.18；双击缩放统一 220ms；
/// 竖划关闭阈值（0.18 高 / 900 速度）单独一套——关闭可逆，允许比翻页更容易触发。
class YmTurnFeel {
  const YmTurnFeel({
    this.spring = const SpringDescription(mass: 1, stiffness: 380, damping: 30),
    this.axisLockPx = 6,
    this.verticalAxisDominance = 1,
    this.turnDistanceRatio = 0.18,
    this.turnVelocity = 600,
    this.blockedTurnResistance = 0.3,
    this.closeDistanceRatio = 0.18,
    this.closeVelocity = 900,
    this.zoomMin = 1,
    this.zoomMax = 4,
    this.overshrinkMin = 0.9,
    this.overshrinkResistance = 0.3,
    this.doubleTapZoom = 2,
    this.collapseBelow = 1.05,
    this.zoomAnimDuration = const Duration(milliseconds: 220),
  });

  /// 全局唯一的一套。宿主需要不同取值时在调用点覆盖单字段，不要另存一份。
  static const YmTurnFeel standard = YmTurnFeel();

  /// 图片查看器：在 [standard] 上把定轴改成「竖向要赢 1.4 倍」，
  /// 45° 上下的斜划不会因为几像素抖动落进竖划关闭。
  static const YmTurnFeel viewer = YmTurnFeel(verticalAxisDominance: 1.4);

  /// 翻页 / 回弹的统一弹簧。ζ≈0.77 欠阻尼，收尾有轻微过冲。
  /// 换页与回弹共用一条：视觉落位早于控制器收尾，别把它改成两条曲线。
  final SpringDescription spring;

  /// 单指定轴阈值（首段位移超过它才分横竖）。
  final double axisLockPx;

  /// 定轴时竖向要赢横向多少倍，才判成竖向。1 = 纯比大小（阅读器口径）；
  /// 查看器用 1.4，45° 上下的斜划仍按横向翻页。
  final double verticalAxisDominance;

  /// 横向翻页位移阈值（× 视口宽）。
  final double turnDistanceRatio;

  /// 横向翻页速度阈值（px/s）。
  final double turnVelocity;

  /// 首/末图朝外拖时的位移系数（只对**本次方向确实翻不出去**的那一侧生效）。
  /// 查看器启用（拖出去 30% 有手感）；漫画阅读器传 1（首末页照旧 1:1 跟手）。
  final double blockedTurnResistance;

  /// 竖划关闭位移阈值（× 视口高，仅查看器）。
  final double closeDistanceRatio;

  /// 竖划关闭速度阈值（px/s，仅查看器）。
  final double closeVelocity;

  /// 缩放上下限。
  final double zoomMin;
  final double zoomMax;

  /// 过缩下限：捏到 [zoomMin] 以后还能再缩到的最小倍率。
  ///
  /// **真机手感参数，可调**。过缩区不是「花活」：倍率被死钳在 1x 时，手指继续
  /// 内收屏幕毫无反应，用户体感是「卡了 / 没识别」，于是再加力，反而更容易撞出
  /// 误操作。给边界留一点点可动的余量，手就知道「已经到底了」。松手回 [zoomMin]。
  final double overshrinkMin;

  /// 过缩小区的阻尼系数：**真机手感参数，可调**。
  /// 小于 1 时，越过 [zoomMin] 的那段增量按这个系数打折（1 就是不打折）。
  final double overshrinkResistance;

  /// 双击放大到的倍率（再双击回到 [zoomMin]）。
  final double doubleTapZoom;

  /// 捏合松手后低于它就收回 1x。
  final double collapseBelow;

  /// 双击缩放动画时长。
  final Duration zoomAnimDuration;
}
