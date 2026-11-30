import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// iOS 式竖向滚动指示：静止不显、滑动后显、停手约 1 秒淡出、可按住拖动。
///
/// 只按方向判：横向一律不挂（胶囊横滑行、分页 PageView 都是横向）。
/// 没有 controller 的滚动块也跳过——滚动条要能拖，就得先有位置可指；
/// 这类多是限高短块，宁可无条，也不硬塞 PrimaryScrollController。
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
    return CupertinoScrollbar(
      controller: controller,
      thickness: 3,
      radius: const Radius.circular(2),
      mainAxisMargin: 2,
      child: child,
    );
  }
}
