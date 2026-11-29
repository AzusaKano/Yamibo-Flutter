// 搜索结果解析（纯函数）+ 取数层的两个纯函数（Location 归一化 / 表单字段抓取）。
//
// 只断言协议与解析：行数、tid、标题去高亮、作者 / 时间 / 版块 / 浏览回复、
// 总数、翻页判据、空结果与 PARSE 兜底。像素与色值留给真机。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_flutter/data/forum/forum_parser.dart';
import 'package:yamibo_flutter/data/forum/forum_search.dart';
import 'package:yamibo_flutter/data/http.dart';

String _fixture() =>
    File('test/samples/forum_search_mobile.html').readAsStringSync();

void main() {
  group('结果列表解析', () {
    test('5 行 / 总数 / 翻页判据', () {
      final page = parseForumSearchList(_fixture());
      expect(page.items.length, 5);
      expect(page.total, 42);
      expect(page.hasNext, isTrue);
      expect(
        page.items.map((e) => e.tid).toList(),
        <String>['578712', '549197', '549198', '549199', '549200'],
      );
    });

    test('标题把高亮标签剥掉，不留多余空格', () {
      final first = parseForumSearchList(_fixture()).items.first;
      // 站点把关键词包成 <strong><font color="#ff0000">…</font></strong>：
      // 是先删标签再取文本，不是「标签换空格」，否则会变成「《 摇曳露营 △」
      expect(first.title, '【动漫速报】 TV动画《摇曳露营△ SEASON4》主PV解禁');
      expect(first.title.contains('<'), isFalse);
      expect(first.title.contains(' 摇曳'), isFalse);
    });

    test('作者 / uid / 时间 / 版块 / fid', () {
      final items = parseForumSearchList(_fixture()).items;
      expect(items[0].authorName, '甲作者');
      expect(items[0].uid, '1001');
      expect(items[0].timeText, '2026-11-7 04:34');
      expect(items[0].forumName, '#動漫區');
      expect(items[0].fid, '5');
      expect(items[1].fid, '49');
      expect(items[2].fid, '30');
    });

    test('浏览 / 回复保留站点原文，不折算', () {
      final items = parseForumSearchList(_fixture()).items;
      expect(items[0].views, '2893');
      expect(items[0].replies, '3');
      // 「1.2万」是站点原文，折算成 12000 就丢了原文
      expect(items[2].views, '1.2万');
      expect(items[3].replies, '0');
    });

    test('末页：「下一页」没有 href、下拉也只到本页 ⇒ hasNext 为 false', () {
      // 末页的真实形态是「两处都到头」：灰钮无 href + 下拉最大页 = 当前页。
      // 只改其中一处不算末页（另一处仍会说明后面还有页）。
      final last = _fixture()
          .replaceFirst(
            RegExp(r'<select id="dumppage">[\s\S]*?</select>'),
            '<select id="dumppage"><option value="1" selected="">第1页</option></select>',
          )
          .replaceFirst(
            '<a href="https://bbs.yamibo.com/search.php?mod=forum&amp;searchid=9001&amp;orderby=dateline&amp;ascdesc=desc&amp;searchsubmit=yes&amp;page=2&amp;mobile=2">下一页</a>',
            '<a class="grey">下一页</a>',
          );
      expect(parseForumSearchList(last).hasNext, isFalse);
    });

    test('分页条里有嵌套 div 时也能认出「下一页」（真机漏判的形态）', () {
      // 旧判据按「分页容器起点 → 第一个 </div>」截块，遇到 `<div class="pgs">`
      // 会把后面的「下一页」整段切掉，明明有第 2 页也判成没有。
      const html = '''
<div class="threadlist_box">
  <h2><em>找到 “x” 相关内容 86 个</em></h2>
  <div class="threadlist cl"><ul><li class="list"><a href="/forum.php?mod=viewthread&amp;tid=1"><div class="threadlist_tit cl"><em>标题</em></div></a></li></ul></div>
  <div class="page"><div class="pgs"><a class="grey">上一页</a></div><a href="/search.php?mod=forum&amp;searchid=1&amp;page=2&amp;mobile=2">下一页</a></div>
</div>''';
      expect(parseForumSearchList(html).hasNext, isTrue);
    });

    test('只有下拉页码、没有「下一页」链接 ⇒ 按最大页号判', () {
      const html = '''
<div class="threadlist_box">
  <h2><em>找到 “x” 相关内容 86 个</em></h2>
  <div class="threadlist cl"><ul><li class="list"><a href="/forum.php?mod=viewthread&amp;tid=1"><div class="threadlist_tit cl"><em>标题</em></div></a></li></ul></div>
  <div class="page"><a class="grey">上一页</a><select id="dumppage">
    <option value="1" selected="">第1页</option><option value="2">第2页</option><option value="3">第3页</option>
  </select></div>
</div>''';
      expect(parseForumSearchList(html).hasNext, isTrue);
    });

    test('下拉页码已选中最后一页 ⇒ hasNext 为 false', () {
      const html = '''
<div class="threadlist_box">
  <h2><em>找到 “x” 相关内容 41 个</em></h2>
  <div class="threadlist cl"><ul><li class="list"><a href="/forum.php?mod=viewthread&amp;tid=1"><div class="threadlist_tit cl"><em>标题</em></div></a></li></ul></div>
  <div class="page"><a class="grey">上一页</a><select id="dumppage">
    <option value="2">第2页</option><option value="3" selected="">第3页</option>
  </select><a class="grey">下一页</a></div>
</div>''';
      expect(parseForumSearchList(html).hasNext, isFalse);
    });

    test('没有分页条 ⇒ hasNext 为 false', () {
      final noPager = _fixture().replaceFirst(RegExp(r'<div class="page">[\s\S]*?</div>'), '');
      expect(parseForumSearchList(noPager).hasNext, isFalse);
    });

    test('空结果：不抛错，行数为 0', () {
      const html = '''
<div class="threadlist_box">
  <h2>结果: <em>找到 “没有这个词” 相关内容 0 个</em></h2>
  <div class="threadlist cl"><ul></ul></div>
  <div class="alert_info">抱歉，没有搜索到相关结果</div>
</div>''';
      final page = parseForumSearchList(html);
      expect(page.items, isEmpty);
      expect(page.total, 0);
      expect(page.hasNext, isFalse);
    });

    test('既没行也不是空结果 ⇒ PARSE（界面给诊断复制）', () {
      expect(
        () => parseForumSearchList('<div class="footer">访客您好</div>'),
        throwsA(isA<YmHttpError>().having((e) => e.code, 'code', 'PARSE')),
      );
    });
  });

  group('Location 归一化', () {
    test('相对地址补前导斜杠（真机踩过的坑）', () {
      expect(
        normalizeResultPath('search.php?mod=forum&searchid=3345&mobile=2'),
        '/search.php?mod=forum&searchid=3345&mobile=2',
      );
    });

    test('带域名的绝对地址只留路径与查询串', () {
      expect(
        normalizeResultPath('https://bbs.yamibo.com/search.php?mod=forum&searchid=1'),
        '/search.php?mod=forum&searchid=1',
      );
    });

    test('已经是正确路径就原样返回', () {
      expect(
        normalizeResultPath('/search.php?mod=forum&searchid=1'),
        '/search.php?mod=forum&searchid=1',
      );
    });
  });

  group('表单字段抓取', () {
    test('只取 search.php 那个表单，字段名运行时读', () {
      const html = '''
<form action="https://bbs.yamibo.com/search.php?mod=forum" method="post">
  <input type="hidden" name="formhash" value="ab12cd">
  <input type="hidden" name="srhfid" value="0">
  <input type="text" name="srchtxt" value="">
  <input type="hidden" name="searchsubmit" value="yes">
  <input type="submit" value="搜索">
</form>
<form action="https://bbs.yamibo.com/member.php?mod=logging" method="post">
  <input type="text" name="username" value="">
</form>''';
      final fields = searchFormFields(html);
      expect(fields['formhash'], 'ab12cd');
      expect(fields['srhfid'], '0');
      expect(fields['searchsubmit'], 'yes');
      expect(fields.containsKey('username'), isFalse);
      // 没 name 的提交按钮不进字段表
      expect(fields.length, 4);
    });

    test('单引号与不引号属性都认', () {
      final fields = searchFormFields(
        "<form action='search.php?mod=forum'><input name=srchtxt value='x'></form>",
      );
      expect(fields['srchtxt'], 'x');
    });
  });
}
