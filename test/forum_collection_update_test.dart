// 合集「检查更新」：纯函数（预填关键词 / 章节闸 / 过滤 / 归属）、
// checker（串行、进度、部分失败）、applier（落位与条数）。
// 不联网：搜索用假实现喂搜索结果，不发任何请求。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_flutter/data/forum/forum_collection.dart';
import 'package:yamibo_flutter/data/forum/forum_collection_update.dart';
import 'package:yamibo_flutter/data/forum/forum_models.dart';
import 'package:yamibo_flutter/pages/forum/forum_collection_update_rules_page.dart';
import 'package:yamibo_flutter/data/http.dart' show YmHttpError;

/// 假搜索：按关键词给一页结果，关键词登记为 null 表示这条规则要失败。
class _FakeSearcher implements CollectionUpdateSearcher {
  _FakeSearcher(this.pages);

  final Map<String, List<ForumSearchItem>?> pages;
  final List<String> started = <String>[];
  int _active = 0;
  int peakActive = 0;

  @override
  Future<ForumSearchSession> start(String keyword) async {
    started.add(keyword);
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

ForumSearchItem _item(String tid, String title, {String author = 'ろここ'}) =>
    ForumSearchItem(tid: tid, title: title, authorName: author);

Collection _collection({
  List<UpdateRule> rules = const <UpdateRule>[],
  List<CollectionGroup>? groups,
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
