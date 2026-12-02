// 合集「检查更新」：纯函数（预填关键词 / 章节闸 / 过滤 / 归属）、
// checker（串行、进度、部分失败）、applier（落位与条数）。
// 不联网：搜索用假实现喂搜索结果，不发任何请求。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_flutter/data/forum/forum_collection.dart';
import 'package:yamibo_flutter/data/forum/forum_collection_source.dart';
import 'package:yamibo_flutter/data/forum/forum_collection_update.dart';
import 'package:yamibo_flutter/data/forum/forum_models.dart';
import 'package:yamibo_flutter/pages/forum/forum_collection_update_rules_page.dart';
import 'package:yamibo_flutter/data/http.dart' show YmHttpError;

/// 假搜索：按关键词给一页结果，关键词登记为 null 表示这条规则要失败。
class _FakeSearcher implements CollectionUpdateSearcher {
  _FakeSearcher(this.pages, {this.order});

  final Map<String, List<ForumSearchItem>?> pages;
  final List<String>? order;
  final List<String> started = <String>[];
  int _active = 0;
  int peakActive = 0;

  @override
  Future<ForumSearchSession> start(String keyword) async {
    started.add(keyword);
    order?.add('search:$keyword');
    final items = pages[keyword];
    if (items == null) throw YmHttpError('搜索不可用', code: 'WAF');
    _active++;
    if (_active > peakActive) peakActive = _active;
    return ForumSearchSession(
      searchId: 's_$keyword',
      keyword: keyword,
      resultPath: '/search.php?mod=forum&searchid=1',
    );
  }

  @override
  Future<ForumSearchResults> page(ForumSearchSession session, int page) async {
    _active--;
    return ForumSearchResults(items: pages[session.keyword]!);
  }
}

/// 假搜索（分页版）：按页码给结果，`hasNext` 由「后面还有没有页」推出，
/// 可指定第几页失败。记录实际请求过的页码，用来钉「翻到几页停」。
class _PagedSearcher implements CollectionUpdateSearcher {
  _PagedSearcher(this.pages, {this.failOnPage});

  /// 下标 0 = 第 1 页。
  final List<List<ForumSearchItem>> pages;
  final int? failOnPage;
  final List<int> requested = <int>[];
  final List<String> started = <String>[];

  @override
  Future<ForumSearchSession> start(String keyword) async {
    started.add(keyword);
    return ForumSearchSession(
      searchId: 's1',
      keyword: keyword,
      resultPath: '/search.php?mod=forum&searchid=1',
    );
  }

  @override
  Future<ForumSearchResults> page(ForumSearchSession session, int page) async {
    requested.add(page);
    if (page == failOnPage) throw YmHttpError('被拦', code: 'WAF');
    return ForumSearchResults(
      items: page <= pages.length ? pages[page - 1] : const <ForumSearchItem>[],
      hasNext: page < pages.length,
      page: page,
    );
  }
}

/// 假来源帖：返回给定 HTML，或直接失败。
class _FakeSource {
  _FakeSource({this.html = '', this.fail = false, this.order});

  final String html;
  final bool fail;
  final List<String>? order;
  final List<String> fetched = <String>[];

  Future<String> fetch(String tid) async {
    fetched.add(tid);
    order?.add('fetch');
    if (fail) throw YmHttpError('读取失败', code: 'NETWORK');
    return html;
  }
}

String _escaped(String text) {
  var out = text.replaceAll('&', '&amp;');
  out = out
      .replaceAll('"', '&quot;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
  return out.replaceAll('\n', '<br>');
}

String _threadFromJson(Map<String, Object?> json) {
  final text = const JsonEncoder.withIndent('  ').convert(json);
  return '<div class="message">${_escaped(text)}</div>';
}

Map<String, Object?> _upstreamJson({
  String name = '甲',
  List<(String, List<String>)> groups = const <(String, List<String>)>[
    ('正篇', <String>['2', '3']),
  ],
}) =>
    <String, Object?>{
      'schema': 'yamibo.collection/3',
      'name': name,
      'groups': <Object?>[
        for (final group in groups)
          <String, Object?>{
            'name': group.$1,
            'entries': <Object?>[
              for (final tid in group.$2)
                <String, Object?>{'tid': tid, 'title': '第$tid话'},
            ],
          },
      ],
    };

ForumSearchItem _item(String tid, String title, {String author = 'ろここ'}) =>
    ForumSearchItem(tid: tid, title: title, authorName: author);

Collection _collection({
  List<UpdateRule> rules = const <UpdateRule>[],
  List<CollectionGroup>? groups,
  String sourceTid = '',
  String sourceFingerprint = '',
}) =>
    Collection(
      id: 'c1',
      name: '若能成为你',
      groups: groups ??
          const <CollectionGroup>[
            CollectionGroup(id: 'g1', name: '正篇'),
            CollectionGroup(id: 'g2', name: '番外'),
          ],
      updateRules: rules,
      updateSourceTid: sourceTid,
      sourceFingerprint: sourceFingerprint,
    );

void main() {
  group('预填关键词', () {
    test('去掉【】装饰、话数与「连载至」尾缀', () {
      Collection named(String name, {String entryTitle = ''}) => Collection(
            id: 'c1',
            name: name,
            groups: <CollectionGroup>[
              CollectionGroup(
                id: 'g1',
                entries: <CollectionEntry>[
                  if (entryTitle.isNotEmpty)
                    CollectionEntry(tid: '1', title: entryTitle),
                ],
              ),
            ],
          );

      expect(
        defaultUpdateKeywordFor(named('【个人汉化】若能成为你 第8话')),
        '若能成为你',
      );
      expect(
        defaultUpdateKeywordFor(named('若能成为你（连载至12话）')),
        '若能成为你',
      );
      expect(defaultUpdateKeywordFor(named('  ')), isNull);
      expect(defaultUpdateKeywordFor(named('第8话')), isNull);
      expect(
        defaultUpdateKeywordFor(named('第8话', entryTitle: '若能成为你 第8话')),
        '若能成为你',
      );
    });

    test('keyword 只是输入框初始文字：不建规则就没有规则', () {
      final c = _collection();
      expect(c.updateRules, isEmpty);
      expect(defaultUpdateRuleFor(c)!.keyword, '若能成为你');
      expect(c.updateRules, isEmpty);
    });

    test('分享 / 资源类型不要求章节闸，其它一律要求', () {
      Collection typed(String kind) =>
          Collection(id: 'c1', name: '甲', kind: kind);
      expect(defaultUpdateRuleFor(typed('分享'))!.chaptersOnly, isFalse);
      expect(defaultUpdateRuleFor(typed('资源'))!.chaptersOnly, isFalse);
      expect(defaultUpdateRuleFor(typed('漫画'))!.chaptersOnly, isTrue);
      expect(defaultUpdateRuleFor(typed(''))!.chaptersOnly, isTrue);
    });
  });

  group('排除词解析', () {
    test('顿号 / 半角逗号 / 全角逗号 / 换行都切，空格不切', () {
      expect(ymParseExcludeWords('番外、公告，通知,其他\n备注'),
          <String>['番外', '公告', '通知', '其他', '备注']);
      expect(ymParseExcludeWords('若能 成为你'), <String>['若能 成为你']);
      expect(ymParseExcludeWords('  '), isEmpty);
    });
  });

  group('章节闸', () {
    test('认第 N 话 / 汉字数词 / 繁体，量词缺失不算', () {
      expect(ymHasChapterNumber('第110话'), isTrue);
      expect(ymHasChapterNumber('第 9 话'), isTrue);
      expect(ymHasChapterNumber('第九话'), isTrue);
      expect(ymHasChapterNumber('第十一回'), isTrue);
      expect(ymHasChapterNumber('第7話'), isTrue);

      expect(ymHasChapterNumber('第2季'), isFalse);
      expect(ymHasChapterNumber('SEASON4'), isFalse);
      expect(ymHasChapterNumber('第110'), isFalse);
      expect(ymHasChapterNumber('公告：休刊一周'), isFalse);
    });
  });

  group('checker', () {
    test('没有规则：一个请求都不发，直接空结果', () async {
      final searcher = _FakeSearcher(<String, List<ForumSearchItem>?>{});
      final checker = ForumCollectionUpdateChecker(searcher: searcher);
      final result = await checker.check(_collection());
      expect(searcher.started, isEmpty);
      expect(result.candidates, isEmpty);
      expect(result.errorCode, isNull);
    });

    test('已在合集里的 tid 不出候选，规则按数组顺序串行跑', () async {
      final searcher = _FakeSearcher(<String, List<ForumSearchItem>?>{
        '甲': <ForumSearchItem>[
          _item('1', '第1话'),
          _item('2', '第2话'),
        ],
        '乙': <ForumSearchItem>[
          _item('3', '第3话'),
        ],
      });
      final checker = ForumCollectionUpdateChecker(searcher: searcher);
      final c = Collection(
        id: 'c1',
        name: '甲',
        groups: const <CollectionGroup>[
          CollectionGroup(
            id: 'g1',
            name: '正篇',
            entries: <CollectionEntry>[
              CollectionEntry(tid: '1', title: '第1话'),
            ],
          ),
        ],
        updateRules: const <UpdateRule>[
          UpdateRule(keyword: '甲'),
          UpdateRule(keyword: '乙'),
        ],
      );
      final result = await checker.check(c);
      expect(searcher.started, <String>['甲', '乙']);
      expect(searcher.peakActive, 1, reason: '规则串行，不并发');
      expect(result.candidates.map((e) => e.tid), <String>['2', '3']);
      expect(result.rulesRun, 2);
      expect(result.rulesFailed, 0);
    });

    test('翻页：第 2 页才有的漏项也收进来，末页没有下一页就不再发请求', () async {
      final searcher = _PagedSearcher(<List<ForumSearchItem>>[
        <ForumSearchItem>[_item('1', '第1话')],
        <ForumSearchItem>[_item('2', '第2话')],
      ]);
      final checker = ForumCollectionUpdateChecker(searcher: searcher);
      final c = Collection(
        id: 'c1',
        name: '甲',
        groups: const <CollectionGroup>[
          CollectionGroup(
            id: 'g1',
            name: '正篇',
            entries: <CollectionEntry>[
              CollectionEntry(tid: '1', title: '第1话'),
            ],
          ),
        ],
        updateRules: const <UpdateRule>[UpdateRule(keyword: '甲')],
      );

      final result = await checker.check(c);

      expect(searcher.requested, <int>[1, 2], reason: '第 2 页是末页，不再请求第 3 页');
      expect(result.candidates.map((e) => e.tid), <String>['2'],
          reason: '第 1 页全是已收录的，漏项在第 2 页');
      expect(result.rulesFailed, 0);
    });

    test('翻页：最多 5 页，页面一直有下一页也不越过上限', () async {
      final searcher = _PagedSearcher(<List<ForumSearchItem>>[
        for (var i = 1; i <= 8; i++) <ForumSearchItem>[_item('$i', '第$i话')],
      ]);
      final checker = ForumCollectionUpdateChecker(searcher: searcher);

      final result = await checker.check(
        _collection(rules: const <UpdateRule>[UpdateRule(keyword: '甲')]),
      );

      expect(searcher.requested, <int>[1, 2, 3, 4, 5]);
      expect(result.candidates.length, kCollectionUpdateMaxPages);
    });

    test('翻页：第 2 页被拦，第 1 页的候选照用，规则记一次失败', () async {
      final searcher = _PagedSearcher(
        <List<ForumSearchItem>>[
          <ForumSearchItem>[_item('1', '第1话')],
          <ForumSearchItem>[_item('2', '第2话')],
          <ForumSearchItem>[_item('3', '第3话')],
        ],
        failOnPage: 2,
      );
      final checker = ForumCollectionUpdateChecker(searcher: searcher);

      final result = await checker.check(
        _collection(rules: const <UpdateRule>[UpdateRule(keyword: '甲')]),
      );

      expect(searcher.requested, <int>[1, 2], reason: '失败后不再翻第 3 页');
      expect(result.candidates.map((e) => e.tid), <String>['1'],
          reason: '半路被拦不该把已收下的候选一起丢掉');
      expect(result.rulesFailed, 1);
      expect(result.errorCode, isNull, reason: '有候选就不报错，界面照常列候选');
    });

    test('取消闸：要求停之后不再翻页、也不起下一条规则', () async {
      final searcher = _PagedSearcher(<List<ForumSearchItem>>[
        <ForumSearchItem>[_item('1', '第1话')],
        <ForumSearchItem>[_item('2', '第2话')],
        <ForumSearchItem>[_item('3', '第3话')],
      ]);
      final checker = ForumCollectionUpdateChecker(searcher: searcher);

      final result = await checker.check(
        _collection(rules: const <UpdateRule>[
          UpdateRule(keyword: '甲'),
          UpdateRule(keyword: '乙'),
        ]),
        // 收到第 1 页就算「用户已经放弃」
        shouldStop: () => searcher.requested.isNotEmpty,
      );

      expect(searcher.requested, <int>[1], reason: '第 1 页之后不再发请求');
      expect(searcher.started, <String>['甲'], reason: '也不起下一条规则');
      expect(result.candidates.map((e) => e.tid), <String>['1']);
    });

    test('进度回调每条规则一次，最后一次的 done 等于总条数', () async {
      final searcher = _FakeSearcher(<String, List<ForumSearchItem>?>{
        '甲': <ForumSearchItem>[],
        '乙': <ForumSearchItem>[],
        '丙': <ForumSearchItem>[],
      });
      final checker = ForumCollectionUpdateChecker(searcher: searcher);
      final calls = <String>[];
      await checker.check(
        _collection(rules: const <UpdateRule>[
          UpdateRule(keyword: '甲'),
          UpdateRule(keyword: '乙'),
          UpdateRule(keyword: '丙'),
        ]),
        onProgress: (done, total) => calls.add('$done/$total'),
      );
      expect(calls, <String>['1/3', '2/3', '3/3']);
    });

    test('同一条 tid 只归第一条命中它的规则', () async {
      final searcher = _FakeSearcher(<String, List<ForumSearchItem>?>{
        '甲': <ForumSearchItem>[_item('9', '第9话')],
        '乙': <ForumSearchItem>[_item('9', '第9话'), _item('10', '第10话')],
      });
      final checker = ForumCollectionUpdateChecker(searcher: searcher);
      final result = await checker.check(_collection(rules: const <UpdateRule>[
        UpdateRule(keyword: '甲'),
        UpdateRule(keyword: '乙'),
      ]));
      expect(result.candidates.length, 2);
      expect(result.candidates.first.ruleKeyword, '甲');
      expect(result.candidates.last.tid, '10');
    });

    test('exclude 命中标题即丢弃；authorName 按名字完全相等', () async {
      final searcher = _FakeSearcher(<String, List<ForumSearchItem>?>{
        '甲': <ForumSearchItem>[
          _item('1', '第1话 番外'),
          _item('2', '第2话', author: '别人'),
          _item('3', '第3话'),
        ],
      });
      final checker = ForumCollectionUpdateChecker(searcher: searcher);
      final result = await checker.check(_collection(rules: const <UpdateRule>[
        UpdateRule(keyword: '甲', exclude: <String>['番外'], authorName: 'ろここ'),
      ]));
      expect(result.candidates.map((e) => e.tid), <String>['3']);
    });

    test('chaptersOnly 打开时，没有话数的帖子被跳过', () async {
      final searcher = _FakeSearcher(<String, List<ForumSearchItem>?>{
        '甲': <ForumSearchItem>[
          _item('1', '公告：休刊一周'),
          _item('2', '第2话'),
        ],
      });
      final checker = ForumCollectionUpdateChecker(searcher: searcher);
      final result = await checker.check(_collection(rules: const <UpdateRule>[
        UpdateRule(keyword: '甲', chaptersOnly: true),
      ]));
      expect(result.candidates.map((e) => e.tid), <String>['2']);
    });

    test('目标组不存在：落第一个组并标记缺失', () async {
      final searcher = _FakeSearcher(<String, List<ForumSearchItem>?>{
        '甲': <ForumSearchItem>[_item('1', '第1话')],
      });
      final checker = ForumCollectionUpdateChecker(searcher: searcher);
      final result = await checker.check(_collection(rules: const <UpdateRule>[
        UpdateRule(keyword: '甲', targetGroupId: 'gone'),
      ]));
      expect(result.candidates.single.targetGroupId, 'g1');
      expect(result.candidates.single.targetMissing, isTrue);
    });

    test('单条规则失败不影响后续，部分失败仍出候选且不给错误码', () async {
      final searcher = _FakeSearcher(<String, List<ForumSearchItem>?>{
        '甲': null,
        '乙': <ForumSearchItem>[_item('1', '第1话')],
      });
      final checker = ForumCollectionUpdateChecker(searcher: searcher);
      final result = await checker.check(_collection(rules: const <UpdateRule>[
        UpdateRule(keyword: '甲'),
        UpdateRule(keyword: '乙'),
      ]));
      expect(searcher.started, <String>['甲', '乙']);
      expect(result.rulesFailed, 1);
      expect(result.candidates.single.tid, '1');
      expect(result.errorCode, isNull);
    });

    test('全部失败：没有候选，带回错误码（界面不能报「已是最新」）', () async {
      final searcher = _FakeSearcher(<String, List<ForumSearchItem>?>{
        '甲': null,
        '乙': null,
      });
      final checker = ForumCollectionUpdateChecker(searcher: searcher);
      final result = await checker.check(_collection(rules: const <UpdateRule>[
        UpdateRule(keyword: '甲'),
        UpdateRule(keyword: '乙'),
      ]));
      expect(result.candidates, isEmpty);
      expect(result.rulesFailed, 2);
      expect(result.errorCode, 'WAF');
    });
  });

  group('更新源', () {
    test('仅源：抓帖子、解析候选，不发任何搜索请求', () async {
      final source = _FakeSource(html: _threadFromJson(_upstreamJson()));
      final searcher = _FakeSearcher(<String, List<ForumSearchItem>?>{});
      final checker = ForumCollectionUpdateChecker(
        searcher: searcher,
        sourceHtmlFetcher: source.fetch,
      );
      final result = await checker.check(_collection(sourceTid: '532897'));

      expect(source.fetched, <String>['532897']);
      expect(searcher.started, isEmpty);
      expect(result.candidates.map((e) => e.tid), <String>['2', '3']);
      expect(result.candidates.every((e) => e.fromSource), isTrue);
      expect(result.rulesRun, 0);
      expect(result.sourceFingerprint, isNotNull);
      expect(result.errorCode, isNull);
    });

    test('源是绝对链接：走站外抓取，不碰论坛帖子接口', () async {
      final forum = _FakeSource(html: _threadFromJson(_upstreamJson()));
      final external = _FakeSource(html: _threadFromJson(_upstreamJson()));
      final checker = ForumCollectionUpdateChecker(
        searcher: _FakeSearcher(<String, List<ForumSearchItem>?>{}),
        sourceHtmlFetcher: forum.fetch,
        externalHtmlFetcher: external.fetch,
      );
      const url = 'http://192.168.31.253:8000/thread.html';
      final result = await checker.check(_collection(sourceTid: url));

      expect(forum.fetched, isEmpty, reason: '绝对链接不该走论坛接口');
      expect(external.fetched, <String>[url]);
      expect(result.candidates.map((e) => e.tid), <String>['2', '3']);
      expect(result.errorCode, isNull);
    });

    test('tid 形态仍走论坛接口（不误判成站外）', () async {
      final forum = _FakeSource(html: _threadFromJson(_upstreamJson()));
      final external = _FakeSource(html: _threadFromJson(_upstreamJson()));
      final checker = ForumCollectionUpdateChecker(
        searcher: _FakeSearcher(<String, List<ForumSearchItem>?>{}),
        sourceHtmlFetcher: forum.fetch,
        externalHtmlFetcher: external.fetch,
      );
      await checker.check(_collection(sourceTid: '532897'));
      expect(forum.fetched, <String>['532897']);
      expect(external.fetched, isEmpty);
    });

    test('仅规则：不抓源', () async {
      final source = _FakeSource();
      final searcher = _FakeSearcher(<String, List<ForumSearchItem>?>{
        '甲': <ForumSearchItem>[_item('1', '第1话')],
      });
      final checker = ForumCollectionUpdateChecker(
        searcher: searcher,
        sourceHtmlFetcher: source.fetch,
      );
      final result = await checker.check(_collection(rules: const <UpdateRule>[
        UpdateRule(keyword: '甲'),
      ]));
      expect(source.fetched, isEmpty);
      expect(result.candidates.single.tid, '1');
      expect(result.candidates.single.fromSource, isFalse);
      expect(result.sourceFingerprint, isNull);
    });

    test('皆无：零请求', () async {
      final source = _FakeSource();
      final searcher = _FakeSearcher(<String, List<ForumSearchItem>?>{});
      final checker = ForumCollectionUpdateChecker(
        searcher: searcher,
        sourceHtmlFetcher: source.fetch,
      );
      final result = await checker.check(_collection());
      expect(source.fetched, isEmpty);
      expect(searcher.started, isEmpty);
      expect(result.candidates, isEmpty);
    });

    test('两者皆用：来源先跑，规则跳过已认领的 tid', () async {
      final order = <String>[];
      final source = _FakeSource(
        html: _threadFromJson(_upstreamJson(
          groups: <(String, List<String>)>[('正篇', <String>['9'])],
        )),
        order: order,
      );
      final searcher = _FakeSearcher(
        <String, List<ForumSearchItem>?>{
          '甲': <ForumSearchItem>[_item('9', '第9话'), _item('10', '第10话')],
        },
        order: order,
      );
      final checker = ForumCollectionUpdateChecker(
        searcher: searcher,
        sourceHtmlFetcher: source.fetch,
      );
      final result = await checker.check(_collection(
        sourceTid: '532897',
        rules: const <UpdateRule>[UpdateRule(keyword: '甲')],
      ));

      expect(order, <String>['fetch', 'search:甲'], reason: '来源先于规则');
      expect(result.candidates.map((e) => e.tid), <String>['9', '10']);
      expect(result.candidates.first.fromSource, isTrue);
      expect(result.candidates.last.fromSource, isFalse);
    });

    test('来源失败不打断规则；只有零候选且有失败才给错误码', () async {
      final source = _FakeSource(fail: true);
      final searcher = _FakeSearcher(<String, List<ForumSearchItem>?>{
        '甲': <ForumSearchItem>[_item('1', '第1话')],
      });
      final checker = ForumCollectionUpdateChecker(
        searcher: searcher,
        sourceHtmlFetcher: source.fetch,
      );
      final withRules = await checker.check(_collection(
        sourceTid: '532897',
        rules: const <UpdateRule>[UpdateRule(keyword: '甲')],
      ));
      expect(withRules.candidates.single.tid, '1');
      expect(withRules.sourceFailed, isTrue);
      expect(withRules.rulesFailed, 0);
      expect(withRules.errorCode, isNull);

      final onlySource = await checker.check(_collection(sourceTid: '532897'));
      expect(onlySource.candidates, isEmpty);
      expect(onlySource.errorCode, 'NETWORK');
      expect(onlySource.sourceFailed, isTrue);
    });

    test('认不出 JSON → SOURCE_MISSING', () async {
      final source = _FakeSource(html: '<div class="message">没有分享内容</div>');
      final checker = ForumCollectionUpdateChecker(
        searcher: _FakeSearcher(<String, List<ForumSearchItem>?>{}),
        sourceHtmlFetcher: source.fetch,
      );
      final result = await checker.check(_collection(sourceTid: '532897'));
      expect(result.errorCode, 'SOURCE_MISSING');
    });

    test('指纹未变：跳过差集，不出候选', () async {
      final json = _upstreamJson();
      final html = _threadFromJson(json);
      final fp = sourceJsonFingerprint(extractCollectionJson(html)!);
      final source = _FakeSource(html: html);
      final checker = ForumCollectionUpdateChecker(
        searcher: _FakeSearcher(<String, List<ForumSearchItem>?>{}),
        sourceHtmlFetcher: source.fetch,
      );
      final result = await checker.check(_collection(
        sourceTid: '532897',
        sourceFingerprint: fp,
      ));
      expect(result.candidates, isEmpty);
      expect(result.sourceFingerprint, fp);
      expect(result.errorCode, isNull);
    });

    test('来源组名映射：同名落对应组，缺组落第一组', () async {
      final source = _FakeSource(
        html: _threadFromJson(_upstreamJson(groups: <(String, List<String>)>[
          ('番外', <String>['5']),
          ('不存在的组', <String>['6']),
        ])),
      );
      final checker = ForumCollectionUpdateChecker(
        searcher: _FakeSearcher(<String, List<ForumSearchItem>?>{}),
        sourceHtmlFetcher: source.fetch,
      );
      final result = await checker.check(_collection(sourceTid: '532897'));
      expect(result.candidates[0].targetGroupId, 'g2');
      expect(result.candidates[1].targetGroupId, 'g1');
      expect(result.candidates.any((e) => e.targetMissing), isFalse);
    });

    test('进度总数 = 来源(0/1) + 规则数', () async {
      final source = _FakeSource(html: _threadFromJson(_upstreamJson()));
      final checker = ForumCollectionUpdateChecker(
        searcher: _FakeSearcher(<String, List<ForumSearchItem>?>{
          '甲': <ForumSearchItem>[],
          '乙': <ForumSearchItem>[],
        }),
        sourceHtmlFetcher: source.fetch,
      );
      final calls = <String>[];
      await checker.check(
        _collection(
          sourceTid: '532897',
          rules: const <UpdateRule>[
            UpdateRule(keyword: '甲'),
            UpdateRule(keyword: '乙'),
          ],
        ),
        onProgress: (done, total) => calls.add('$done/$total'),
      );
      expect(calls, <String>['1/3', '2/3', '3/3']);
    });
  });

  group('applier', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('ym_collection_update_test');
      ForumCollectionStore.resetForTest();
    });

    tearDown(() {
      ForumCollectionStore.resetForTest();
      tempDir.deleteSync(recursive: true);
    });

    test('追加到目标组末尾，返回实际条数；重复 tid 跳过', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      final g1 = store.byId(c.id)!.groups.first.id;
      final g2 = store.addGroup(c.id, '番外')!;
      store.addEntry(collectionId: c.id, tid: '1', title: '第1话', groupId: g1);

      final added = applyUpdateCandidates(c.id, <CollectionUpdateCandidate>[
        CollectionUpdateCandidate(tid: '2', title: '第2话', ruleKeyword: '甲', targetGroupId: g1),
        CollectionUpdateCandidate(tid: '1', title: '第1话', ruleKeyword: '甲', targetGroupId: g1),
        CollectionUpdateCandidate(tid: '3', title: '番外1', ruleKeyword: '甲', targetGroupId: g2),
      ]);

      expect(added, 2);
      final after = store.byId(c.id)!;
      expect(after.groups.first.entries.map((e) => e.tid), <String>['1', '2']);
      expect(after.groups.last.entries.map((e) => e.tid), <String>['3']);
      // 序号 = 数组顺序：新条目在末尾
      expect(after.flatEntries.map((e) => e.tid), <String>['1', '2', '3']);
    });

    test('目标组为 null 或已不存在 → 第一个组', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      final g1 = store.byId(c.id)!.groups.first.id;
      store.addGroup(c.id, '番外');

      applyUpdateCandidates(c.id, <CollectionUpdateCandidate>[
        CollectionUpdateCandidate(tid: '2', title: 'a', ruleKeyword: '甲'),
        CollectionUpdateCandidate(tid: '3', title: 'b', ruleKeyword: '甲', targetGroupId: 'gone'),
      ]);
      expect(store.byId(c.id)!.groups.first.id, g1);
      expect(
        store.byId(c.id)!.groups.first.entries.map((e) => e.tid),
        <String>['2', '3'],
      );
    });
  });
}
