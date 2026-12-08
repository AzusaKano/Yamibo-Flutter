import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../data/backup.dart';
import '../data/forum/forum_collection.dart';
import '../data/forum/forum_track.dart';
import '../data/library.dart';
import '../data/native_bridge.dart';
import '../design/theme.dart';
import '../design/tokens.dart';
import '../design/widgets/lists.dart';
import '../design/widgets/offline_controls.dart' show ymBytes;
import '../design/widgets/rows.dart';
import '../design/widgets/sheet.dart';
import '../design/widgets/top_bar.dart';

/// 整机备份与恢复。
///
/// 一页两件事：把五类本地数据导成一个 JSON、把这样一个 JSON 合并回来。
/// 导出直接跑（几十毫秒，不弹确认）；导入先出预览，预览里的数字就是执行后
/// 会发生的写入（同一份 [YmBackupPlan]，不重算）。
class BackupPage extends StatefulWidget {
  const BackupPage({super.key});

  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  /// 执行中两行同时置空回调（不可点），文字与几何不变。不引入转圈。
  bool _busy = false;

  /// 竖向滚动条要能拖，就得有位置可指。写法与「关于」「阅读历史」一致。
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    return Scaffold(
      body: Column(
        children: [
          const YmTopBar(leading: YmBackButton(), title: '备份与恢复'),
          Expanded(
            child: ListenableBuilder(
              listenable: Listenable.merge(<Listenable>[
                YmLibrary.instance,
                ForumTrackStore.instance,
                ForumCollectionStore.instance,
              ]),
              builder: (context, _) {
                final lib = YmLibrary.instance;
                final track = ForumTrackStore.instance;
                final collections = ForumCollectionStore.instance;
                final tracked = track.trackedCount;
                return ListView(
                  controller: _scroll,
                  padding: const EdgeInsets.only(bottom: 28),
                  children: [
                    const YmGroupTitle('本机数据'),
                    YmCardList(
                      children: [
                        _infoRow('本地书架', '${lib.shelf.length} 本'),
                        _infoRow('阅读历史', '${lib.history.length} 条'),
                        _infoRow('论坛追帖', '$tracked 条'),
                        _infoRow(
                          '论坛历史',
                          '${track.recordCount - tracked} 条',
                        ),
                        _infoRow('合集', '${collections.collections.length} 个'),
                      ],
                    ),
                    const YmGroupTitle('备份文件'),
                    YmCardList(
                      children: [
                        YmActionRow(
                          title: '导出备份',
                          value: '保存到「下载/Yamibo/backups」',
                          showChevron: false,
                          onTap: _busy ? null : _export,
                        ),
                        YmActionRow(
                          title: '从文件导入',
                          value: '与本机数据合并，不会删除现有内容',
                          showChevron: false,
                          onTap: _busy ? null : _import,
                        ),
                      ],
                    ),
                    const YmGroupTitle('使用说明'),
                    Container(
                      margin: const EdgeInsets.symmetric(
                        horizontal: YmLayout.pagePad,
                      ),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: c.card,
                        borderRadius: BorderRadius.circular(YmRadius.box),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          _note(
                            c,
                            '备份范围包含书架、阅读历史、论坛追帖、论坛浏览历史和合集。',
                          ),
                          const SizedBox(height: 8),
                          _note(c, '不包含离线下载的内容、在线书签、登录状态与阅读偏好。'),
                          const SizedBox(height: 8),
                          _note(c, '备份文件未加密，其中包含阅读记录，请妥善保管。'),
                          const SizedBox(height: 8),
                          _note(c, '论坛历史最多保留最近 200 条，导入时如有超出，将优先保留较新的记录。'),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /* ------------------------------- 导出 ------------------------------- */

  Future<void> _export() async {
    final lib = YmLibrary.instance;
    final track = ForumTrackStore.instance;
    final collections = ForumCollectionStore.instance;
    final shelf = lib.shelf.length;
    final history = lib.history.length;
    final tracked = track.trackedCount;
    final forumHistory = track.recordCount - tracked;
    final collectionCount = collections.collections.length;

    if (shelf + history + tracked + forumHistory == 0 &&
        collectionCount == 0) {
      // 五项全 0 时不导出空文件。
      await showYmAlert(context, title: '本机还没有可备份的记录。');
      return;
    }

    setState(() => _busy = true);
    try {
      final body = await ymBuildBackup();
      final text = const JsonEncoder.withIndent('  ').convert(body);
      final saved = await YmNative.exportFile(
        name: 'YMbackup-${_stamp(DateTime.now())}.json',
        content: text,
        subdir: 'backups',
      );
      if (!mounted) return;
      if (saved.ok) {
        await showYmAlert(
          context,
          title: '已导出',
          content:
              '已保存到「${saved.path}」。'
              '共 ${shelf + history + tracked + forumHistory} 条记录、'
              '$collectionCount 个合集（书架 $shelf · 阅读历史 $history · '
              '追帖 $tracked · 论坛历史 $forumHistory）。',
        );
      } else if (saved.error == 'permission') {
        await showYmAlert(
          context,
          title: '需要存储权限',
          content: '这台机器往「下载」写文件要存储权限。授权后再导出一次即可。',
        );
      } else {
        await showYmAlert(context, title: '导出失败', content: '导出失败，请稍后再试。');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /* ------------------------------- 导入 ------------------------------- */

  Future<void> _import() async {
    setState(() => _busy = true);
    try {
      final picked = await YmNative.pickTextFileEx();
      if (!mounted) return;
      // 取消静默留在本页；其余失败都要提示。
      if (picked.error == 'cancel') return;
      if (picked.error == 'tooLarge') {
        await showYmAlert(context, title: '文件超过 4 MB，不是备份文件。');
        return;
      }
      if (picked.error.isNotEmpty) {
        await showYmAlert(context, title: '文件读取失败，请重新选择。');
        return;
      }

      final YmBackupFile file;
      try {
        file = ymParseBackup(picked.text);
      } on YmBackupException catch (e) {
        if (!mounted) return;
        await showYmAlert(context, title: _parseMessage(e.code));
        return;
      }

      final plan = ymPlanBackup(file);
      if (!mounted) return;
      final confirmed = await showYmSheet<bool>(
        context,
        builder: (ctx) => _ImportPreview(
          plan: plan,
          fileName: picked.name,
          bytes: picked.bytes,
        ),
      );
      if (confirmed != true || !mounted) return;

      final result = await ymApplyBackup(plan);
      if (!mounted) return;
      await showYmAlert(
        context,
        title: '导入完成',
        content: _resultText(result),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static String _parseMessage(String code) {
    switch (code) {
      case YmBackupError.tooNew:
        return '备份来自更新版本的客户端，更新应用后再导入。';
      case YmBackupError.empty:
        return '备份里没有可导入的内容。';
      default:
        return '这个文件不是百合会的备份。';
    }
  }

  /// 结果按分区列：书架恒占第一行；阅读历史 / 追帖 / 论坛历史按 `touched > 0`；
  /// 合集按新增与跳过分行。
  static String _resultText(YmBackupResult r) {
    final shelf = r.library.shelf;
    final history = r.library.history;
    final tracked = r.tracks.tracked;
    final forumHistory = r.tracks.history;
    final lines = <String>['书架 新增 ${shelf.added} · 已有 ${shelf.kept}'];
    if (history.touched > 0) {
      lines.add('阅读历史 新增 ${history.added} · 更新 ${history.updated}');
    }
    if (tracked.touched > 0) {
      lines.add('论坛追帖 新增 ${tracked.added} · 更新 ${tracked.updated}');
    }
    if (forumHistory.touched > 0) {
      lines.add('论坛历史 新增 ${forumHistory.added} · 更新 ${forumHistory.updated}');
    }
    if (r.collections.added > 0) {
      lines.add('合集 新增 ${r.collections.added}');
    }
    if (r.collections.skipped > 0) {
      lines.add('跳过 ${r.collections.skipped} 个同名同结构的合集。');
    }
    if (r.tracks.truncated > 0) {
      lines.add(
        '论坛历史导入后 ${r.tracks.untrackedBefore} 条，'
        '按 200 条保留最近 ${r.tracks.untrackedAfter} 条。',
      );
    }
    return lines.join('\n');
  }

  static Widget _infoRow(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
    child: YmInfoRow(label: label, value: value),
  );

  static Widget _note(YmColors c, String text) => Text(
    text,
    style: TextStyle(fontSize: YmFont.small12, height: 1.7, color: c.text2),
  );

  /// `YMbackup-20261207-1937.json` 里的时间戳。
  static String _stamp(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}${two(t.month)}${two(t.day)}-'
        '${two(t.hour)}${two(t.minute)}';
  }
}

/// 导入预览：上面是这个文件是谁、多大、什么时候导的、哪个版本；
/// 下面是五个分区「文件里有多少 / 会新增几条 / 会更新几条 / 保留或跳过几条」。
///
/// 数字全部来自同一份 [YmBackupPlan]，确认后原样执行，不再重算。
class _ImportPreview extends StatelessWidget {
  const _ImportPreview({
    required this.plan,
    required this.fileName,
    required this.bytes,
  });

  final YmBackupPlan plan;
  final String fileName;
  final int bytes;

  @override
  Widget build(BuildContext context) {
    final file = plan.file;
    final lib = plan.library.result;
    final tracks = plan.tracks.result;
    final collections = plan.collections.counts;

    final version = file.appVersion.isEmpty
        ? '—'
        : file.appBuild > 0
        ? '${file.appVersion} (${file.appBuild})'
        : file.appVersion;
    final exportedAt = ymRecentTimeText(file.exportedAt, labelToday: true);

    final tip = StringBuffer(
      plan.hasChanges
          ? '导入内容会与本机数据合并。重复条目保留较新的阅读进度；'
                '名称和内容相同的合集不会重复导入。'
          : '没有发现需要导入的新内容。',
    );
    if (plan.truncated > 0) {
      tip.write(
        '\n导入后 ${tracks.untrackedBefore} 条，'
        '按 200 条保留最近 ${tracks.untrackedAfter} 条。',
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const YmSheetHeader(title: '导入预览', showClose: false),
        Flexible(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                YmCardList(
                  margin: EdgeInsets.zero,
                  children: [
                    _row('文件', fileName.isEmpty ? '—' : fileName),
                    _row('大小', ymBytes(bytes)),
                    _row('导出于', exportedAt.isEmpty ? '—' : exportedAt),
                    _row('版本', version),
                  ],
                ),
                const SizedBox(height: 14),
                YmCardList(
                  margin: EdgeInsets.zero,
                  children: [
                    _row(
                      '本地书架',
                      _line(file.shelfCount, [
                        ('新增', lib.shelf.added),
                        ('已有', lib.shelf.kept),
                      ]),
                    ),
                    _row(
                      '阅读历史',
                      _line(file.historyCount, [
                        ('新增', lib.history.added),
                        ('更新', lib.history.updated),
                        ('保留', lib.history.kept),
                      ]),
                    ),
                    _row(
                      '论坛追帖',
                      _line(file.forumTrackCount, [
                        ('新增', tracks.tracked.added),
                        ('更新', tracks.tracked.updated),
                        ('保留', tracks.tracked.kept),
                      ]),
                    ),
                    _row(
                      '论坛历史',
                      _line(file.forumHistoryCount, [
                        ('新增', tracks.history.added),
                        ('更新', tracks.history.updated),
                        ('保留', tracks.history.kept),
                      ]),
                    ),
                    _row(
                      '合集',
                      _line(file.collectionCount, [
                        ('新增', collections.added),
                        ('跳过', collections.skipped),
                      ]),
                    ),
                  ],
                ),
                YmTip(
                  tip.toString(),
                  margin: const EdgeInsets.only(top: 12, bottom: 2),
                ),
              ],
            ),
          ),
        ),
        YmSheetActions(
          cancelText: '取消',
          confirmText: '导入',
          confirmEnabled: plan.hasChanges,
          onCancel: () => Navigator.of(context).pop(),
          onConfirm: () => Navigator.of(context).pop(true),
        ),
      ],
    );
  }

  /// `文件 12 · 新增 8 · 已有 4`：分项为 0 时不占位。
  static String _line(int total, List<(String, int)> extra) {
    final parts = <String>['文件 $total'];
    for (final (label, count) in extra) {
      if (count > 0) parts.add('$label $count');
    }
    return parts.join(' · ');
  }

  static Widget _row(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
    child: YmInfoRow(label: label, value: value),
  );
}
