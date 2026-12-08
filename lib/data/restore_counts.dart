/// 恢复计数的公共口径。
///
/// 三个 store 的备份导入共用同一组字段名，界面直接按这三个数拼文案：
/// - [added]：本机没有、从文件新增的条数；
/// - [updated]：本机有、被文件覆盖的条数；
/// - [kept]：本机有、保留本机的条数（相等也算保留）。
///
/// 三个 store 并列，互不 import；公共计数放在这里。
class YmRestoreCounts {
  const YmRestoreCounts({this.added = 0, this.updated = 0, this.kept = 0});

  static const YmRestoreCounts zero = YmRestoreCounts();

  final int added;
  final int updated;
  final int kept;

  /// 真正改到本机的条数（新增 + 更新）。界面的「有没有要导入的东西」看它。
  int get touched => added + updated;

  bool get isEmpty => added == 0 && updated == 0 && kept == 0;
}

/// 合集恢复的计数：合集只判「新建 / 跳过」，没有「更新」这一档。
class YmCollectionRestoreCounts {
  const YmCollectionRestoreCounts({this.added = 0, this.skipped = 0});

  final int added;
  final int skipped;

  int get touched => added;

  bool get isEmpty => added == 0 && skipped == 0;
}
