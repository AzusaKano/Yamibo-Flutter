// 搜索页：四态 / 空结果 / 翻页去重 / 冷却 / IME 只触发一次。
//
// 不联网：ForumHttp.debugHandler 按 URL 喂合成结果页。节流用注入的实例
// （内存存储 + 可控时钟），不碰真机文件。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_flutter/data/forum/forum_http.dart';
import 'package:yamibo_flutter/data/forum/forum_search_rate.dart';
import 'package:yamibo_flutter/data/http.dart' show YmHttpError;
import 'package:yamibo_flutter/design/theme.dart';
import 'package:yamibo_flutter/pages/forum/forum_search_page.dart';

/// 内存版冷却存储（真机走 forum_search_state.json）。
class _MemStore implements ForumSearchStateStore {
  int? lastAt;
  @override
  Future<int?> readLastAt() async => lastAt;
  @override
  Future<void> writeLastAt(int ms) async => lastAt = ms;
}

String _row(int i, {String? tid}) {
  final id = tid ?? '${500000 + i}';
  return '''
<li class="list">
  <div class="threadlist_top cl">
    <a href="https://bbs.yamibo.com/home.php?mod=space&amp;uid=$i&amp;mobile=2" class="mimg"><img src="a.jpg"></a>
    <div class="muser">
      <h3><a href="https://bbs.yamibo.com/home.php?mod=space&amp;uid=$i&amp;mobile=2" class="mmc">作者$i</a></h3>
      <span class="mtime">2026-11-7 04:34</span>
    </div>
  </div>
  <a href="https://bbs.yamibo.com/forum.php?mod=viewthread&amp;tid=$id&amp;mobile=2">
    <div class="threadlist_tit cl"><em>第 $i 条<strong><font color="#ff0000">摇曳露营</font></strong>主题</em></div>
  </a>
  <div class="threadlist_foot cl">
    <ul>
      <li class="mr"><a href="https://bbs.yamibo.com/forum.php?mod=forumdisplay&amp;fid=5&amp;mobile=2">#動漫區</a></li>
      <li><i class="dm-eye-fill"></i>${i * 10}</li>
      <li><i class="dm-chat-s-fill"></i>$i</li>
    </ul>
  </div>
</li>''';
}

/// [tids] 指定每行 tid（翻页去重要用同一 tid 制造重复行）。
String _resultHtml({
  int rows = 3,
  int total = 42,
  bool hasNext = false,
  List<String>? tids,
  int startIndex = 1,
}) {
  final body = StringBuffer()
    ..write('<div class="threadlist_box">')
    ..write('<h2>结果: <em>找到 “<span class="emfont">摇曳露营</span>” 相关内容 $total 个</em></h2>')
    ..write('<div class="threadlist cl"><ul>');
  for (var i = 0; i < rows; i++) {
    body.write(_row(startIndex + i, tid: tids != null && i < tids.length ? tids[i] : null));
  }
  body.write('</ul></div><div class="page">');
  if (hasNext) {
    body.write('<a href="https://bbs.yamibo.com/search.php?mod=forum&amp;searchid=9001&amp;page=2&amp;mobile=2">下一页</a>');
  } else {
    body.write('<a class="grey">下一页</a>');
  }
  body.write('</div></div>');
  return body.toString();
}

const _formHtml = '''
<form action="https://bbs.yamibo.com/search.php?mod=forum" method="post">
  <input type="hidden" name="formhash" value="ab12cd">
  <input type="hidden" name="srhfid" value="0">
  <input type="text" name="srchtxt" value="">
  <input type="hidden" name="searchsubmit" value="yes">
</form>''';

void main() {
  late List<String> urls;
  late ForumSearchRate rate;
  late _MemStore store;
  late DateTime now;

  setUp(() {
    urls = <String>[];
    store = _MemStore();
    now = DateTime(2026, 1, 1, 12);
    rate = ForumSearchRate(store: store, clock: () => now);
  });

  tearDownAll(() => ForumHttp.debugHandler = null);

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final colors = ymPalette(YmThemeId.yamibo, Brightness.light);
    await tester.pumpWidget(MaterialApp(
      theme: buildYmTheme(colors, Brightness.light),
      builder: (context, child) => YmScope(
        colors: colors,
        themeId: YmThemeId.yamibo,
        onThemeChanged: (_) {},
        child: child ?? const SizedBox.shrink(),
      ),
      home: ForumSearchPage(rate: rate),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> submit(WidgetTester tester, [String kw = '摇曳露营']) async {
    await tester.enterText(find.byType(TextField), kw);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
  }

  /// 默认桩：表单页 / POST / 结果页。结果页按 `page=` 参数分支。
  void stub({
    String? page1,
    String? page2,
    ForumRawResponse Function()? post,
    Object? throwOnResult,
    Duration? delay,
  }) {
    ForumHttp.debugHandler = (url) async {
      urls.add(url);
      if (url.contains('searchid')) {
        if (delay != null) await Future<void>.delayed(delay);
        if (throwOnResult != null) throw throwOnResult;
        if (url.contains('page=2')) {
          return ForumRawResponse(status: 200, body: page2 ?? _resultHtml(rows: 3, total: 6));
        }
        return ForumRawResponse(status: 200, body: page1 ?? _resultHtml());
      }
      if (url.endsWith('mod=forum')) {
        return post?.call() ??
            const ForumRawResponse(
              status: 302,
              body: '',
              location: 'search.php?mod=forum&searchid=9001&orderby=dateline&mobile=2',
            );
      }
      return const ForumRawResponse(status: 200, body: _formHtml);
    };
  }

  testWidgets('正常态：计数行 + 结果行（标题高亮已剥）', (tester) async {
    stub();
    await pump(tester);
    await submit(tester);

    expect(find.text('找到 42 个'), findsOneWidget);
    expect(find.textContaining('第 1 条'), findsOneWidget);
    // 高亮标签被剥掉后不会留下标签字面量
    expect(find.textContaining('<strong>'), findsNothing);
  });

  testWidgets('空结果：「没有找到相关内容」+ 去网页版', (tester) async {
    stub(
      page1: '<div class="threadlist_box"><h2><em>找到 “xx” 相关内容 0 个</em></h2>'
          '<div class="threadlist cl"><ul></ul></div>'
          '<div class="alert_info">抱歉，没有搜索到相关结果</div></div>',
    );
    await pump(tester);
    await submit(tester);

    expect(find.text('没有找到相关内容'), findsOneWidget);
    expect(find.text('去网页版搜索'), findsOneWidget);
  });

  testWidgets('网络失败态：标题与「重试」', (tester) async {
    stub(throwOnResult: Exception('boom'));
    await pump(tester);
    await submit(tester);

    expect(find.text('搜索失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('去验证'), findsNothing);
  });

  testWidgets('挑战页：只有「去验证」一个按钮（不出现重试）', (tester) async {
    // 通道识别到验证页时会抛 code=WAF（识别逻辑由 forum_waf_test 覆盖），
    // 这里只验界面：错误态收束成单按钮「去验证」。
    stub(throwOnResult: YmHttpError('需要验证', code: 'WAF'));
    await pump(tester);
    await submit(tester);

    expect(find.text('去验证'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('登录失效：整屏登录提示', (tester) async {
    stub(
      post: () => const ForumRawResponse(
        status: 302,
        body: '',
        location: 'member.php?mod=logging&action=login',
      ),
    );
    await pump(tester);
    await submit(tester);

    expect(find.textContaining('搜索需要登录'), findsOneWidget);
  });

  testWidgets('翻页：触底取第 2 页；同 tid 只留一行', (tester) async {
    // 第 1 页 12 行；第 2 页前 3 行与第 1 页重复（翻页边界站点会吐重复）
    final p1 = List<String>.generate(12, (i) => '${600000 + i}');
    final p2 = <String>[...p1.sublist(0, 3), '700001', '700002'];
    stub(
      page1: _resultHtml(rows: 12, total: 17, hasNext: true, tids: p1),
      // 第 2 页标题从「第 101 条」起，避免与第 1 页同名，方便断言去重结果
      page2: _resultHtml(rows: 5, total: 17, hasNext: false, tids: p2, startIndex: 101),
    );
    await pump(tester);
    await submit(tester);

    await tester.drag(find.byType(ListView), const Offset(0, -3000));
    await tester.pumpAndSettle();

    expect(urls.where((u) => u.contains('page=2')).length, 1);
    // 前 3 条 tid 与第 1 页重复 ⇒ 整行丢弃（标题也不该出现）；后 2 条是新的
    expect(find.textContaining('第 101 条'), findsNothing);
    expect(find.textContaining('第 103 条'), findsNothing);
    await tester.drag(find.byType(ListView), const Offset(0, -2000));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 105 条'), findsOneWidget);
  });

  testWidgets('翻页在途时连点页脚只发一次（并发闸）', (tester) async {
    // 列表短到页脚直接可见（不靠滚动触发），这样两次点击都能落在按钮上
    stub(
      page1: _resultHtml(rows: 3, total: 40, hasNext: true),
      page2: _resultHtml(rows: 3, total: 40, hasNext: false, startIndex: 101),
      // 让第 2 页慢一点回来，好在「请求在途」时再点一次
      delay: const Duration(milliseconds: 300),
    );
    await pump(tester);
    await submit(tester);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    final more = find.text('加载更多');
    expect(more, findsOneWidget);
    await tester.tap(more);
    await tester.tap(more); // 在途期间再点一次
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(urls.where((u) => u.contains('page=2')).length, 1,
        reason: '在途期间的点击必须被 _loading 闸挡住');
  });

  testWidgets('冷却：连搜两次，第二次提示「操作频繁」且不发请求', (tester) async {
    stub();
    await pump(tester);
    await submit(tester);
    final before = urls.length;

    await submit(tester);

    expect(urls.length, before, reason: '冷却期内不该再发请求');
    expect(find.textContaining('操作频繁'), findsOneWidget);
  });

  testWidgets('搜索框内的「搜索」动作能触发搜索（不只靠 IME 键）', (tester) async {
    stub();
    await pump(tester);
    await tester.enterText(find.byType(TextField), '摇曳露营');
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();

    expect(urls.where((u) => u.contains('searchid')).length, 1);
    expect(find.text('找到 42 个'), findsOneWidget);
  });

  testWidgets('IME 搜索键触发搜索，只发一次结果页请求', (tester) async {
    stub();
    await pump(tester);
    await tester.enterText(find.byType(TextField), '摇曳露营');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(urls.where((u) => u.contains('searchid')).length, 1);
  });
}
