import 'package:flutter/material.dart';

import '../../data/forum/forum_auth.dart';
import '../../data/forum/forum_models.dart';
import '../../data/forum/forum_search.dart';
import '../../data/forum/forum_search_rate.dart';
import '../../data/http.dart' show YmHttpError;
import '../../design/pressable.dart';
import '../../design/theme.dart';
import '../../design/tokens.dart';
import '../../design/widgets/async_view.dart';
import '../../design/widgets/glyph.dart';
import '../../design/widgets/lists.dart';
import '../../design/widgets/state_view.dart';
import '../../design/widgets/top_bar.dart';
import '../../design/widgets/toast.dart';
import '../../design/ym_route.dart';
import 'forum_login_page.dart';
import 'forum_thread_page.dart' as thread_page;
import 'forum_web.dart';

/// 论坛全站搜索（原生屏）。
///
/// 口径（2026-11-28 真机探针确认，交接文档 §3.5）：结果页原生可取，不需要借证。
/// 取数走 [ForumSearchClient]，节流走 [ForumSearchRate]（10.5s 冷却 + 串行），
/// 翻页不受冷却限制（同一 `searchid`，代价低）。
///
/// 五种态：正常 / 空结果 / 网络失败 / 需验证（WAF）/ 登录后使用。
/// 「去网页版搜索」是长期退路（站点形状变了、原生解析抽不出行时还有路可走）。
class ForumSearchPage extends StatefulWidget {
  const ForumSearchPage({super.key, this.client, this.rate});

  /// 测试注入用；真机走默认实现。
  final ForumSearchClient? client;
  final ForumSearchRate? rate;

  @override
  State<ForumSearchPage> createState() => _ForumSearchPageState();
}

class _ForumSearchPageState extends State<ForumSearchPage> {
  static final ForumSearchClient _defaultClient = ForumSearchClient();

  final _controller = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _tids = <String>{};

  ForumSearchSession? _session;
  final List<ForumSearchItem> _items = <ForumSearchItem>[];
  int? _total;
  bool _hasNext = false;
  int _page = 0;

  bool _loading = false;
  bool _submitted = false;
  bool _loginRequired = false;
  String? _error;
  String? _errorCode;

  String get _keyword => _controller.text.trim();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    // 进页自动聚焦（§5.5）：用户是抱着「我要搜东西」来的，多点一次没意义
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    if (_scroll.position.extentAfter > 240) return;
    _loadMore();
  }

  /// 提交搜索：先过冷却，再取会话 + 第 1 页。
  Future<void> _submit() async {
    final keyword = _keyword;
    if (keyword.isEmpty) return;
    if (_loading) return;

    final rate = widget.rate ?? ForumSearchRate.instance;
    final wait = await rate.retryAfterSeconds();
    if (!mounted) return;
    if (wait > 0) {
      // 显示「还要等 N 秒」而不是转圈：用户知道要等多久，不会以为卡住
      showYmToast(context, '操作频繁，$wait 秒后再试');
      return;
    }
    if (!await rate.begin()) {
      if (!mounted) return;
      showYmToast(context, '操作频繁，1 秒后再试');
      return;
    }

    setState(() {
      _loading = true;
      _submitted = true;
      _error = null;
      _errorCode = null;
      _loginRequired = false;
      _items.clear();
      _tids.clear();
      _session = null;
      _total = null;
      _hasNext = false;
      _page = 0;
    });
    try {
      final client = widget.client ?? _defaultClient;
      final session = await client.start(keyword);
      final first = await client.page(session, 1);
      if (!mounted) return;
      setState(() {
        _session = session;
        _total = first.total;
        _page = 1;
        _hasNext = first.hasNext;
        _appendItems(first.items);
      });
    } catch (e) {
      if (!mounted) return;
      _handleError(e);
    } finally {
      rate.end();
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 翻页：同一 `searchid` 只换页码，**不碰冷却**。
  Future<void> _loadMore() async {
    final session = _session;
    if (session == null || _loading || !_hasNext) return;
    setState(() {
      _loading = true;
      _error = null;
      _errorCode = null;
    });
    try {
      final client = widget.client ?? _defaultClient;
      final next = await client.page(session, _page + 1);
      if (!mounted) return;
      setState(() {
        _page += 1;
        _hasNext = next.hasNext;
        _appendItems(next.items);
      });
    } catch (e) {
      if (!mounted) return;
      _handleError(e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 翻页去重：同一 tid 只留一行（站点在翻页边界会重复吐同一条）。
  void _appendItems(List<ForumSearchItem> items) {
    for (final item in items) {
      if (item.tid.isEmpty || !_tids.add(item.tid)) continue;
      _items.add(item);
    }
  }

  void _handleError(Object e) {
    if (e is YmHttpError && e.isLoginRequired) {
      setState(() => _loginRequired = true);
      return;
    }
    setState(() {
      _error = e is YmHttpError ? e.message : '加载失败';
      _errorCode = e is YmHttpError ? e.code : null;
    });
  }

  /// 挑战层唯一出口（0.1.19 口径）：网页壳里完成验证 → 自动关页 → 重试。
  Future<void> _openWafVerify() async {
    await openForumWafVerifyPage(context);
    if (mounted) _submit();
  }

  /// 长期退路：网页版搜索（站点自己的形态）。
  Future<void> _openWeb() {
    return openForumWeb(
      context,
      path: '/search.php?mod=forum&mobile=2',
      title: '论坛搜索',
    );
  }

  void _openThread(ForumSearchItem item) {
    // 与板块页同一个原生帖子入口（只带 tid：搜索行不需要预先塞标题 / 版块名）
    thread_page.openForumThread(
      context,
      ForumThreadSummary(tid: item.tid, title: item.title),
    );
  }

  Future<void> _goLogin() async {
    await Navigator.of(context).push(ymRoute(const ForumLoginPage(), snapshot: false));
    if (!mounted) return;
    if (ForumSession.loggedIn) _submit();
  }

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    return Scaffold(
      body: Column(
        children: [
          YmTopBar(
            leading: const YmBackButton(),
            title: '论坛搜索',
            // 网页版退路放顶栏（与其它页「在网页打开」同一位置口径），
            // 不塞在搜索框右边——那里是输入区，混一个跳转动作会让人以为
            // 「网页版」是搜索范围的一种选择。
            trailing: YmCircleButton(
              // 自绘地球（YmGlyphKind.globe），不用 Material 图标：
              // 论坛组件范围的口径是不出现 Material Icons
              icon: YmGlyph(kind: YmGlyphKind.globe, size: 20, color: c.textStrong),
              semanticLabel: '在网页版搜索',
              onTap: _openWeb,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(YmLayout.pagePad, 14, YmLayout.pagePad, 8),
            child: _SearchField(
              controller: _controller,
              focus: _focus,
              onSubmit: _submit,
            ),
          ),
          Expanded(child: _buildBody(c)),
        ],
      ),
    );
  }

  Widget _buildBody(YmColors c) {
    if (_loginRequired) {
      // YmLoginRequired 自带滚动容器，这里不能再套一层 ListView（会拿不到高度）
      return YmLoginRequired(desc: '搜索需要登录论坛账号。', onLogin: _goLogin);
    }

    if (!_submitted) {
      // 初态什么都不写：顶栏是「论坛搜索」、输入框占位是「搜索帖子」，
      // 再补一行「输入关键词后按搜索」只是复述操作步骤。
      return const SizedBox.shrink();
    }

    if (_items.isEmpty && _loading) return const YmSkeletonRows(count: 6);

    if (_items.isEmpty && _error != null) {
      // WAF：只有「去验证」一个按钮（重试拿不到新凭据）；其余照旧「重试」
      return ListView(children: [
        YmStateView(
          title: '搜索失败',
          desc: _error,
          actionLabel: _errorCode == 'WAF' ? '去验证' : '重试',
          onAction: _errorCode == 'WAF' ? _openWafVerify : _submit,
        ),
      ]);
    }

    if (_items.isEmpty) {
      // 空结果也留退路：网页版能搜到的词，原生解析未必一个不漏
      return ListView(children: [
        YmStateView(
          title: '没有找到相关内容',
          desc: '换个关键词试试，或去网页版搜索。',
          actionLabel: '去网页版搜索',
          onAction: _openWeb,
        ),
      ]);
    }

    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.only(bottom: 8),
      children: [
        if (_total != null && _total! > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(YmLayout.pagePad, 2, YmLayout.pagePad, 8),
            child: Text(
              '找到 $_total 个',
              style: TextStyle(fontSize: YmFont.small12, color: c.text3),
            ),
          ),
        YmCardList(
          children: [
            for (final item in _items)
              _SearchRow(item: item, onTap: () => _openThread(item)),
          ],
        ),
        YmLoadMore(
          loading: _loading,
          hasMore: _hasNext,
          doneText: '已全部加载',
          onTap: _loadMore,
        ),
        if (_error != null) YmTip(_error!),
      ],
    );
  }
}

/// 搜索输入行，**尺寸以资产包为准**（`RTGo_UI_System/publish/rtgo-flutter-ui`
/// 的 `SlateSheetSearchBox`）：**44 高**、横向内距 12、`inputOnBg`、`ctrl` 圆角、
/// 文字 `body14`、占位 `text2`、光标 `brandInk`。
///
/// ⚠ **不加资产件左侧那枚搜索放大镜**：百合会这边定的是不要（登记在
/// `docs/forum-ui-audit.md` 例外 E-5）。别看到资产有就补回来——阅读侧搜索框、
/// 书架搜索框也都不带。
///
/// 也别跟表单输入（`SlateInput`，46 高 / 横向 14 / `inputOnCard`）混成一档：
/// 搜索框 44、表单输入 46，两个数都是资产里的定值。
class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.focus,
    required this.onSubmit,
  });

  final TextEditingController controller;
  final FocusNode focus;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    return Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: c.inputOnBg,
        borderRadius: BorderRadius.circular(YmRadius.ctrl),
      ),
      // Row 的交叉轴居中负责文字垂直位置（定高盒子里 Container 会把 TextField
      // 顶到上沿，这就是「文字偏高」的来源）。
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focus,
              textInputAction: TextInputAction.search,
              // IME 搜索键只触发一次：页面在 _submit 里用 _loading 把连点挡住
              onSubmitted: (_) => onSubmit(),
              style: TextStyle(fontSize: YmFont.body14, color: c.text),
              cursorColor: c.brandInk,
              decoration: InputDecoration(
                isDense: true,
                contentPadding: EdgeInsets.zero,
                border: InputBorder.none,
                hintText: '搜索帖子',
                hintStyle: TextStyle(fontSize: YmFont.body14, color: c.text2),
              ),
            ),
          ),
          YmPressable(
            kind: YmPressKind.row,
            radius: BorderRadius.circular(YmRadius.chip),
            onTap: onSubmit,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              child: Text(
                '搜索',
                style: TextStyle(
                  fontSize: YmFont.sub13,
                  fontWeight: FontWeight.w800,
                  color: c.brandInk,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 结果行：标题（两行钳字）+ 作者 · 时间 · 版块，右侧「N 阅 / N 回」。
///
/// 不做成 [YmForumThreadRow]：那条行把浏览 / 回复当 int 排版（`_fmt` 折算），
/// 搜索结果里站点给的是**原文**（`1.2万` 这类），折算会丢信息。
class _SearchRow extends StatelessWidget {
  const _SearchRow({required this.item, required this.onTap});

  final ForumSearchItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    final meta = <String>[
      if (item.authorName.isNotEmpty) item.authorName,
      if (item.timeText.isNotEmpty) item.timeText,
      if (item.forumName.isNotEmpty) item.forumName,
    ];
    return YmPressable(
      kind: YmPressKind.row,
      radius: BorderRadius.zero,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              item.title.isEmpty ? '（无标题）' : item.title,
              style: TextStyle(
                fontSize: YmFont.strong16,
                fontWeight: FontWeight.w700,
                height: 1.42,
                color: c.text,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    meta.join(' · '),
                    style: TextStyle(fontSize: YmFont.small12, color: c.text3),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                if (item.views.isNotEmpty || item.replies.isNotEmpty)
                  Text(
                    [
                      if (item.views.isNotEmpty) '${item.views} 阅',
                      if (item.replies.isNotEmpty) '${item.replies} 回',
                    ].join(' · '),
                    style: TextStyle(fontSize: YmFont.small12, color: c.text3),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
