import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// iOS 式竖向滚动指示：静止不显、滑动后显、停手约 1 秒淡出、可按住拖动。
///
/// 只按方向判：横向一律不挂（胶囊横滑行、分页 PageView 都是横向）。
/// 竖向滚动块都挂条：`Scrollable` 没有显式 controller 时用内部 fallback，
/// 传到这里的 controller 不会为空；空值分支只是兜底。
///
/// 为什么不用 Material 的 `Scrollbar`：它的淡出是 600ms，偏急；而且没有
/// 「按住变粗」那一下。`CupertinoScrollbar` 照 iOS 做：1200ms 后开始淡、
/// 250ms 淡完、按住变粗并带触感，正是要的形态。
///
/// 内缩值（crossAxisMargin）由 `CupertinoScrollbar` 自己定死 3，
/// 不能传参：贴死右边缘会被 Android 手势导航的返回手势抢，3 正好也留了这截。
class YmScrollBehavior extends MaterialScrollBehavior {
  const YmScrollBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    if (axisDirectionToAxis(details.direction) == Axis.horizontal) return child;
    final controller = details.controller;
    if (controller == null) return child;
    return _YmScrollRail(controller: controller, child: child);
  }
}

/// 条的端部避让（2026-12-01 口径）：
///
/// 「页面上有没有顶栏 / 底栏」等同于「这个列表的矩形有没有贴住屏幕边」——
/// 贴哪边，条就在哪边让出 [edgeGap]，免得端部被屏幕圆角与系统栏吃掉。
///
/// 用几何判而不是让页面自己声明，图的是两件事：
/// 1. 有顶栏没底栏的页面占大多数（帖子 / 板块 / 列表 / 合集），
///    逐页声明要改二十多个文件，而且新页面容易忘；
/// 2. 阅读器的顶栏是会自动隐藏的——隐藏时列表真的贴住了屏幕顶，
///    页面级的静态声明说不清这种「同一页两种状态」。
///
/// 量矩形要等 layout 完，所以第一帧按「都不避让」画，量到之后才修正。
/// 条只在滚动时显形，这一帧的差别看不见；只在值变了才 setState，
/// 不会因为量矩形而每帧重建。
class _YmScrollRail extends StatefulWidget {
  const _YmScrollRail({required this.controller, required this.child});

  final ScrollController controller;
  final Widget child;

  @override
  State<_YmScrollRail> createState() => _YmScrollRailState();
}

class _YmScrollRailState extends State<_YmScrollRail> {
  /// 端部让出的固定距离。28 是常见屏幕圆角半径的量级：
  /// 条端点离屏幕边 28 之后，跨轴那 3px 的内缩已经足够躲开圆弧。
  static const double edgeGap = 28;

  /// 判「贴边」的容差：布局取整会差零点几像素。
  static const double _epsilon = 0.5;

  double _top = 0;
  double _bottom = 0;
  bool _measureScheduled = false;

  @override
  void initState() {
    super.initState();
    _scheduleMeasure();
  }

  @override
  void didUpdateWidget(_YmScrollRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    _scheduleMeasure();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 横竖屏、分屏、系统栏显隐都会改 MediaQuery，跟着重量一次。
    _scheduleMeasure();
  }

  void _scheduleMeasure() {
    if (_measureScheduled) return;
    _measureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureScheduled = false;
      if (mounted) _measure();
    });
  }

  void _measure() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    // 这里读的是**外层**的 MediaQuery（State 的 context 在自己注入的那份之上），
    // 拿到的才是系统栏的真实内缩，不会被自己刚写进去的避让值带偏。
    final mq = MediaQuery.maybeOf(context);
    final viewSize = View.of(context).physicalSize / View.of(context).devicePixelRatio;
    final screen = (mq != null && !mq.size.isEmpty) ? mq.size : viewSize;
    final safeTop = mq?.padding.top ?? 0;
    final safeBottom = mq?.padding.bottom ?? 0;
    final top = rect.top <= safeTop + _epsilon ? edgeGap : 0.0;
    final bottom = rect.bottom >= screen.height - safeBottom - _epsilon ? edgeGap : 0.0;
    if (top == _top && bottom == _bottom) return;
    setState(() {
      _top = top;
      _bottom = bottom;
    });
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.maybeOf(context);
    final bar = CupertinoScrollbar(
      controller: widget.controller,
      thickness: 3,
      radius: const Radius.circular(2),
      mainAxisMargin: 2,
      // 内容拿回原来那份 MediaQuery：避让只作用于条，安全区一个像素不动。
      child: mq == null ? widget.child : MediaQuery(data: mq, child: widget.child),
    );
    if (mq == null) return bar;
    return MediaQuery(
      data: mq.copyWith(
        padding: EdgeInsets.only(
          left: mq.padding.left,
          top: _top,
          right: mq.padding.right,
          bottom: _bottom,
        ),
      ),
      child: bar,
    );
  }
}
