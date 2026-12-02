import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_flutter/data/cache/ym_cache_store.dart';
import 'package:yamibo_flutter/data/forum/collection_edit_rules.dart';
import 'package:yamibo_flutter/data/forum/forum_collection_cover.dart';
import 'package:yamibo_flutter/data/forum/forum_models.dart';
import 'package:yamibo_flutter/data/forum/forum_collection.dart';
import 'package:yamibo_flutter/data/forum/forum_track.dart';

/// 合集数据面回归：落盘往返 / 副本命名 / 判重 / tid 收敛 / codec 双读 / 文案口径。
/// 进度一律来自 [ForumTrackStore]，合集自己不存第二套进度。
void main() {
  late Directory tempDir;
  late File saveFile;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('ym_forum_collection_test');
    saveFile =
        File('${tempDir.path}${Platform.pathSeparator}ym_forum_collections.json');
    ForumCollectionStore.resetForTest(file: saveFile);
    ForumTrackStore.resetForTest();
  });

  tearDown(() {
    ForumCollectionStore.resetForTest();
    ForumTrackStore.resetForTest();
    tempDir.deleteSync(recursive: true);
  });

  group('结构', () {
    test('新建合集自带一个无名组，组名空串不当作组头', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection();
      expect(c.groups.length, 1);
      expect(c.groups.first.isUnnamed, isTrue);
      expect(c.entryCount, 0);
    });

    test('重复加入同一 tid 返回 false 且不落第二条', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      expect(
        store.addEntry(collectionId: c.id, tid: '579451', title: '第1话'),
        isTrue,
      );
      expect(
        store.addEntry(collectionId: c.id, tid: '579451', title: '第1话'),
        isFalse,
      );
      expect(store.byId(c.id)!.entryCount, 1);
    });

    test('跨组移动后序号按全局顺序重排，且与数组顺序一致', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      final g2 = store.addGroup(c.id, '番外')!;
      for (var i = 1; i <= 3; i++) {
        store.addEntry(collectionId: c.id, tid: '57945$i', title: '第$i话');
      }
      store.moveEntry(
        collectionId: c.id,
        tid: '579451',
        toGroupId: g2,
        toIndex: 0,
      );
      final flat = store.byId(c.id)!.flatEntries.map((e) => e.tid).toList();
      expect(flat, <String>['579452', '579453', '579451']);
      // 序号 = 数组下标 + 1
      expect(flat.indexOf('579451') + 1, 3);
    });

    test('同组上移在边界处不动，不跨组', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      store.addEntry(collectionId: c.id, tid: '1');
      store.addEntry(collectionId: c.id, tid: '2');
      expect(store.nudgeEntry(c.id, '1', -1), isFalse);
      expect(store.nudgeEntry(c.id, '2', 1), isFalse);
      expect(store.nudgeEntry(c.id, '2', -1), isTrue);
      expect(store.byId(c.id)!.flatEntries.map((e) => e.tid), <String>['2', '1']);
    });

    test('折叠状态随合集持久化', () async {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      final g = store.addGroup(c.id, '正篇')!;
      store.toggleGroupCollapsed(c.id, g);
      expect(store.byId(c.id)!.isCollapsed(g), isTrue);
      await ForumCollectionStore.saveNow();

      ForumCollectionStore.resetForTest(file: saveFile);
      await ForumCollectionStore.load();
      expect(ForumCollectionStore.instance.byId(c.id)!.isCollapsed(g), isTrue);
    });

    test('删组合集删光后留一个无名组，不会留在零组的空壳状态', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      final g1 = store.byId(c.id)!.groups.first.id;
      final g2 = store.addGroup(c.id, '番外')!;
      store.deleteGroup(c.id, g1);
      store.deleteGroup(c.id, g2);
      expect(store.byId(c.id)!.groups.length, 1);
      expect(store.byId(c.id)!.groups.first.isUnnamed, isTrue);
    });
  });

  group('落盘', () {
    test('往返：结构、来源、折叠、条目名原样读回', () async {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '若能成为你', intro: 'ろここ');
      store.addEntry(collectionId: c.id, tid: '579451', title: '第1话');
      store.addGroup(c.id, '番外');
      store.renameEntry(c.id, '579451', '第一话（改）');
      await ForumCollectionStore.saveNow();
      expect(saveFile.existsSync(), isTrue);

      ForumCollectionStore.resetForTest(file: saveFile);
      await ForumCollectionStore.load();
      final back = ForumCollectionStore.instance.collections.single;
      expect(back.name, '若能成为你');
      expect(back.intro, 'ろここ');
      expect(back.origin, CollectionOrigin.manual);
      expect(back.groups.length, 2);
      expect(back.groups.first.entries.single.title, '第一话（改）');
    });

    test('坏档按空列表，不抛错', () async {
      saveFile.writeAsStringSync('{不是 json');
      await ForumCollectionStore.load();
      expect(ForumCollectionStore.instance.collections, isEmpty);
    });

    test('合集落盘不写入进度字段：JSON 里没有任何 percent / lastPid', () async {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      store.addEntry(collectionId: c.id, tid: '579451', title: '第1话');
      await ForumCollectionStore.saveNow();
      final raw = saveFile.readAsStringSync();
      expect(raw.contains('readerPercent'), isFalse);
      expect(raw.contains('lastPid'), isFalse);
    });
  });

  group('更新规则与类型（本地）', () {
    test('updateRules / lastCheckedAt / kind 落盘往返', () async {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      final g = store.addGroup(c.id, '正篇')!;
      store.setKind(c.id, '漫画');
      store.setUpdateRules(c.id, <UpdateRule>[
        UpdateRule(
          keyword: '甲',
          exclude: const <String>['番外'],
          chaptersOnly: true,
          targetGroupId: g,
        ),
      ]);
      store.markChecked(c.id);
      await ForumCollectionStore.saveNow();

      ForumCollectionStore.resetForTest(file: saveFile);
      await ForumCollectionStore.load();
      final back = ForumCollectionStore.instance.byId(c.id)!;
      expect(back.kind, '漫画');
      expect(back.updateRules.single.keyword, '甲');
      expect(back.updateRules.single.exclude, <String>['番外']);
      expect(back.updateRules.single.targetGroupId, g);
      expect(back.lastCheckedAt, greaterThan(0));
    });

    test('缺字段按空：老档里没有这些键 → 空规则 / 0 / 空类型', () {
      final c = Collection.fromLocalJson(<String, Object?>{
        'id': 'c1',
        'name': '甲',
        'groups': <Object?>[
          <String, Object?>{'id': 'g1', 'name': '', 'entries': <Object?>[]},
        ],
      });
      expect(c.updateRules, isEmpty);
      expect(c.lastCheckedAt, 0);
      expect(c.kind, '');
    });

    test('新建合集没有规则；删掉唯一规则后 lastCheckedAt 不连带清', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      expect(c.updateRules, isEmpty, reason: '规则即开关：新建就是没有更新能力');

      store.setUpdateRules(c.id, <UpdateRule>[const UpdateRule(keyword: '甲')]);
      store.markChecked(c.id);
      final checkedAt = store.byId(c.id)!.lastCheckedAt;
      expect(checkedAt, greaterThan(0));

      store.setUpdateRules(c.id, const <UpdateRule>[]);
      expect(store.byId(c.id)!.updateRules, isEmpty);
      expect(store.byId(c.id)!.lastCheckedAt, checkedAt);
    });

    test('检查更新不碰「最近更新」：合集不会因此跳到书架最前', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      store.setUpdateRules(c.id, <UpdateRule>[const UpdateRule(keyword: '甲')]);
      final afterRule = store.byId(c.id)!.updatedAt;

      store.markChecked(c.id);
      expect(store.byId(c.id)!.updatedAt, afterRule);
      expect(store.byId(c.id)!.lastCheckedAt, greaterThan(0));
    });

    test('空白关键词的规则不落库、不读出', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      store.setUpdateRules(c.id, <UpdateRule>[
        const UpdateRule(keyword: '  '),
        const UpdateRule(keyword: '甲'),
      ]);
      expect(store.byId(c.id)!.updateRules.length, 1);

      final decoded = Collection.fromLocalJson(<String, Object?>{
        'id': 'c1',
        'updateRules': <Object?>[
          <String, Object?>{'keyword': ''},
          <String, Object?>{'keyword': '乙'},
        ],
      });
      expect(decoded.updateRules.single.keyword, '乙');
    });

    test('导入：规则跟过来，目标组 id 重映射到新组的 id', () {
      final store = ForumCollectionStore.instance;
      final decoded = const YamiboCollectionCodec().decode(<String, Object?>{
        'schema': 'yamibo.collection/3',
        'name': '甲',
        'groups': <Object?>[
          <String, Object?>{
            'name': '正篇',
            'entries': <Object?>[
              <String, Object?>{'tid': '1', 'title': 'a'},
            ],
          },
          <String, Object?>{
            'name': '番外',
            'entries': <Object?>[
              <String, Object?>{'tid': '2', 'title': 'b'},
            ],
          },
        ],
        'updateRules': <Object?>[
          <String, Object?>{
            'keyword': '甲',
            'exclude': <Object?>['番外'],
            'author': '',
            'chaptersOnly': true,
            'targetGroup': '番外',
          },
        ],
      });
      final imported = store.importCollection(decoded);
      final fanwai = imported.groups.firstWhere((g) => g.name == '番外');
      expect(imported.updateRules.single.targetGroupId, fanwai.id);
      expect(
        imported.updateRules.single.targetGroupId,
        isNot(decoded.updateRules.single.targetGroupId),
        reason: '组 id 是导入时重编的，规则必须跟着映射',
      );
      expect(imported.lastCheckedAt, 0, reason: '导入别人的合集从「从未检查」开始');
    });
  });

  group('副本命名与判重', () {
    test('剥掉（导入）/（导入 2）后缀后再比名字', () {
      expect(
        ForumCollectionStore.stripCopySuffix('若能成为你（导入）'),
        '若能成为你',
      );
      expect(
        ForumCollectionStore.stripCopySuffix('若能成为你（导入 2）'),
        '若能成为你',
      );
      expect(ForumCollectionStore.stripCopySuffix('名称'), '名称');
    });

    test('同名判重认副本后缀，不同名不判重', () {
      final store = ForumCollectionStore.instance;
      store.createCollection(name: '若能成为你');
      expect(store.hasName('若能成为你'), isTrue);
      expect(store.hasName('若能成为你（导入）'), isTrue);
      expect(store.hasName('短篇集'), isFalse);
    });

    test('副本名顺延：导入 / 导入 2 / 导入 3', () {
      final store = ForumCollectionStore.instance;
      store.createCollection(name: '甲');
      final first = store.importCollection(
        const YamiboCollectionCodec().decode(<String, Object?>{
          'schema': 'yamibo.collection/2',
          'name': '甲',
          'groups': <Object?>[
            <String, Object?>{
              'name': '',
              'entries': <Object?>[
                <String, Object?>{'tid': '1', 'title': 'a'},
              ],
            },
          ],
        }),
      );
      expect(first.name, '甲（导入）');
      final second = store.importCollection(
        const YamiboCollectionCodec().decode(<String, Object?>{
          'schema': 'yamibo.collection/2',
          'name': '甲',
          'groups': <Object?>[
            <String, Object?>{
              'name': '',
              'entries': <Object?>[
                <String, Object?>{'tid': '1', 'title': 'a'},
              ],
            },
          ],
        }),
      );
      expect(second.name, '甲（导入 2）');
      // 编号进的是 id / 组 id，不是 tid：导入不改条目身份
      expect(second.flatEntries.single.tid, '1');
    });

    test('导入永远新建副本：同名不覆盖，条目 id 全新', () {
      final store = ForumCollectionStore.instance;
      final original = store.createCollection(name: '甲');
      store.addEntry(collectionId: original.id, tid: '11', title: 'a');
      final copy = store.importCollection(store.byId(original.id)!);
      expect(copy.id, isNot(original.id));
      expect(copy.groups.first.id, isNot(store.byId(original.id)!.groups.first.id));
      expect(store.collections.length, 2);
      expect(store.byId(original.id)!.name, '甲');
    });
  });

  group('tid 收敛', () {
    const resolver = YamiboTidResolver();

    test('三种 URL 形态都收敛成纯 tid', () {
      expect(
        resolver.resolve('https://bbs.yamibo.com/thread-579458-1-1.html')?.tid,
        '579458',
      );
      expect(
        resolver.resolve('https://bbs.yamibo.com/forum.php?mod=viewthread&tid=579458')
            ?.tid,
        '579458',
      );
      expect(resolver.resolve('?tid=579458&page=2')?.tid, '579458');
      expect(resolver.resolve('579458')?.tid, '579458');
    });

    test('认不出就返回 null，不猜', () {
      expect(resolver.resolve('misc.php?mod=tag&id=123&type=thread'), isNull);
      expect(resolver.resolve('第1话'), isNull);
      expect(resolver.resolve(''), isNull);
    });

    test('多行粘贴按行拆、保序去重', () {
      final refs = resolver.resolveAll(
        'thread-579451-1-1.html\n579452\nhttps://x/forum.php?tid=579451\n乱写',
      );
      expect(refs.map((e) => e.tid), <String>['579451', '579452']);
    });
  });

  group('codec', () {
    const codec = YamiboCollectionCodec();

    test('v3 导出：schema / kind / source / groups / ext 齐全，不含 id 与进度', () {
      final c = Collection(
        id: 'c1',
        name: '若能成为你',
        intro: 'ろここ',
        groups: <CollectionGroup>[
          CollectionGroup(
            id: 'g1',
            name: '正篇',
            entries: const <CollectionEntry>[
              CollectionEntry(tid: '579451', title: '第1话'),
            ],
          ),
          const CollectionGroup(id: 'g2'),
        ],
        credit: '整理者',
      );
      final json = codec.encode(c);
      expect(json['schema'], 'yamibo.collection/3');
      expect(json['coverTid'], '579451');
      expect(json.containsKey('id'), isFalse);
      expect(json['ext'], isEmpty);
      expect(json['kind'], '');
      expect(json['updateRules'], isEmpty);
      expect(json.containsKey('lastCheckedAt'), isFalse);
      expect(json.containsKey('updateEnabled'), isFalse);
      expect((json['source'] as Map<String, Object?>)['credit'], '整理者');
      final groups = json['groups'] as List<Object?>;
      expect(groups.length, 2);
      expect((groups.last as Map<String, Object?>)['name'], '');
      final entry =
          ((groups.first as Map<String, Object?>)['entries'] as List<Object?>).single
              as Map<String, Object?>;
      expect(entry, <String, Object?>{'tid': '579451', 'title': '第1话'});
    });

    test('v1 双读：顶层 entries 平铺合并成一个无名组', () {
      final c = codec.decode(<String, Object?>{
        'name': '旧合集',
        'entries': <Object?>[
          <String, Object?>{'tid': '11', 'title': 'a'},
          <String, Object?>{'tid': '12', 'title': 'b'},
        ],
      });
      expect(c.groups.length, 1);
      expect(c.groups.single.isUnnamed, isTrue);
      expect(c.flatEntries.map((e) => e.tid), <String>['11', '12']);
      expect(YamiboCollectionCodec.legacyDecoded, isTrue);
    });

    test('v3 往返：编码后再解码，名字 / 组 / 条目不变，且不算旧格式', () {
      final c = Collection(
        id: 'c1',
        name: '甲',
        intro: '说明',
        groups: <CollectionGroup>[
          CollectionGroup(
            id: 'g1',
            name: '正篇',
            entries: const <CollectionEntry>[
              CollectionEntry(tid: '11', title: 'a'),
              CollectionEntry(tid: '12', title: 'b'),
            ],
          ),
        ],
      );
      final back = codec.decode(codec.encode(c));
      expect(back.name, '甲');
      expect(back.intro, '说明');
      expect(back.groups.single.name, '正篇');
      expect(back.flatEntries.map((e) => e.tid), <String>['11', '12']);
      expect(YamiboCollectionCodec.legacyDecoded, isFalse);
    });

    test('没有任何条目就拒绝导入', () {
      expect(
        () => codec.decode(<String, Object?>{'schema': 'yamibo.collection/2', 'groups': <Object?>[]}),
        throwsFormatException,
      );
    });
  });

  group('展示口径', () {
    test('副行四种形态：空 / 全失效 / 还没开始读 / 读到 X', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      expect(CollectionSummary.of(c, tracks: ForumTrackStore.instance).subtitle,
          '空合集');

      store.addEntry(collectionId: c.id, tid: '11', title: '第1话');
      store.addEntry(collectionId: c.id, tid: '12', title: '第2话');
      var cur = store.byId(c.id)!;
      expect(CollectionSummary.of(cur).subtitle, '共 2 条 · 还没开始读');

      store.replaceInvalid(c.id, <String>{'11'});
      cur = store.byId(c.id)!;
      expect(CollectionSummary.of(cur).subtitle, '共 2 条 · 还没开始读 · 1 条失效');

      store.replaceInvalid(c.id, <String>{'11', '12'});
      cur = store.byId(c.id)!;
      expect(CollectionSummary.of(cur).subtitle, '共 2 条 · 全部失效');
    });

    test('读到 X 取合集内最近读的那条的显示名，进度读追帖记录', () {
      final store = ForumCollectionStore.instance;
      final tracks = ForumTrackStore.instance;
      final c = store.createCollection(name: '甲');
      store.addEntry(collectionId: c.id, tid: '11', title: '第1话');
      store.addEntry(collectionId: c.id, tid: '12', title: '第2话');

      tracks.recordReaderProgress(
        tid: '11',
        tocPid: 'p1',
        tocIndex: 0,
        tocTitle: '',
        percent: 1.0,
      );
      tracks.recordReaderProgress(
        tid: '12',
        tocPid: 'p2',
        tocIndex: 1,
        tocTitle: '',
        percent: 0.6,
      );

      final summary = CollectionSummary.of(store.byId(c.id)!);
      expect(summary.subtitle, '共 2 条 · 读到 第2话');
      expect(summary.stateText('11'), '已看完');
      expect(summary.stateText('12'), '读到 60%');
    });

    test('条目名兜底：自定义 → 帖子标题 → 第 N 条', () {
      final store = ForumCollectionStore.instance;
      final tracks = ForumTrackStore.instance;
      final c = store.createCollection(name: '甲');
      store.addEntry(collectionId: c.id, tid: '11', title: '');
      store.addEntry(collectionId: c.id, tid: '12', title: '条目自带名');
      tracks.updateMeta(tid: '11', title: '帖子标题');

      final summary = CollectionSummary.of(store.byId(c.id)!);
      expect(summary.displayName(store.byId(c.id)!.flatEntries.first), '帖子标题');
      expect(summary.displayName(store.byId(c.id)!.flatEntries.last), '条目自带名');

      store.addEntry(collectionId: c.id, tid: '13', title: '');
      final summary2 = CollectionSummary.of(store.byId(c.id)!);
      expect(summary2.displayName(store.byId(c.id)!.flatEntries.last), '第 3 条');
    });
  });

  group('失效运行期', () {
    test('失效不落盘、不入导出，只影响状态', () async {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      store.addEntry(collectionId: c.id, tid: '11', title: 'a');
      store.setInvalid(c.id, '11', true);
      await ForumCollectionStore.saveNow();
      expect(saveFile.readAsStringSync().contains('"invalid"'), isFalse);

      final summary = CollectionSummary.of(store.byId(c.id)!);
      expect(summary.stateOf('11'), CollectionEntryState.invalid);
    });
  });

  test('删除合集只删结构，追帖记录与进度不动', () {
    final store = ForumCollectionStore.instance;
    final tracks = ForumTrackStore.instance;
    final c = store.createCollection(name: '甲');
    store.addEntry(collectionId: c.id, tid: '11', title: 'a');
    tracks.track(tid: '11', title: '帖子甲');
    tracks.recordReaderProgress(
      tid: '11',
      tocPid: 'p1',
      tocIndex: 0,
      tocTitle: '第1话',
      percent: 0.4,
    );

    expect(store.deleteCollection(c.id), isTrue);
    expect(store.collections, isEmpty);
    expect(tracks.isTracked('11'), isTrue);
    expect(tracks.recordOf('11')!.readerPercent, 0.4);
  });

  test('落盘内容能被 jsonDecode 重新读出（不是靠字符串拼的假档）', () async {
    final store = ForumCollectionStore.instance;
    final c = store.createCollection(name: '甲');
    store.addEntry(collectionId: c.id, tid: '11', title: 'a');
    await ForumCollectionStore.saveNow();
    final json = jsonDecode(saveFile.readAsStringSync()) as Map<String, Object?>;
    final list = json['collections'] as List<Object?>;
    expect((list.single as Map<String, Object?>)['name'], '甲');
  });

  group('改名规则', () {
    test('整名重设：模板含 {n}，序号从开始数字连续走', () {
      const rule = CollectionRenameRule(replacement: '第{n}话', startNumber: 1);
      expect(rule.apply('旧名字', 0), '第1话');
      expect(rule.apply('旧名字', 11), '第12话');
    });

    test('补零宽度跟着「开始数字」框里的写法', () {
      // 键入 01 → 两位
      const padded =
          CollectionRenameRule(replacement: '{n}', startNumber: 1, padWidth: 2);
      expect(padded.apply('a', 0), '01');
      expect(padded.apply('a', 9), '10');
      // 不补零就是原样
      const plain = CollectionRenameRule(replacement: '{n}', startNumber: 8);
      expect(plain.apply('a', 0), '8');
    });

    test('整名替换不含 {n}：整批同名，不拼序号', () {
      const fixed = CollectionRenameRule(replacement: '第话');
      expect(fixed.apply('旧', 0), '第话');
      expect(fixed.apply('另一个名字', 5), '第话', reason: '不含 {n} 就不编号');
      // 保留原名再前后补号走正则通道，不再有单独的位置控件
      const before = CollectionRenameRule(
        pattern: r'^(.*)$',
        replacement: r'{n}$1',
      );
      expect(before.apply('第7话 转', 0), '1第7话 转');
      const after = CollectionRenameRule(
        pattern: r'^(.*)$',
        replacement: r'$1{n}',
      );
      expect(after.apply('第7话 转', 0), '第7话 转1');
    });

    test('正则替换：捕获组与 {n} 同时可用', () {
      const rule = CollectionRenameRule(pattern: r'第(\d+)话', replacement: '第{n}话');
      expect(rule.apply('第7话', 0), '第1话');
      expect(rule.apply('第8话', 1), '第2话');

      const keepGroup = CollectionRenameRule(pattern: r'(\d+)', replacement: r'卷$1-{n}');
      // 只替换匹配到的那一段，前后的字保留
      expect(keepGroup.apply('第7话', 2), '第卷7-3话');
    });

    test('非法正则不合法；模板与匹配都空才不可用', () {      expect(const CollectionRenameRule(pattern: '(').patternValid, isFalse);
      expect(const CollectionRenameRule(pattern: '(').isUsable, isFalse);
      // 有匹配段、替换为空 = 删除匹配段，这是可用规则
      expect(const CollectionRenameRule(pattern: 'x').isUsable, isTrue);
      expect(const CollectionRenameRule().isUsable, isFalse);
    });

    test('预览取第一条算', () {
      const rule = CollectionRenameRule(pattern: r'\d+', replacement: '{n}');
      expect(rule.preview('第7话'), '第7话 → 第1话');
    });

    test('递减编号：号码范围不变，列表第一条拿最大号', () {
      const rule = CollectionRenameRule(
        replacement: '第{n}话',
        descending: true,
      );
      expect(rule.apply('a', 0, total: 3), '第3话');
      expect(rule.apply('b', 1, total: 3), '第2话');
      expect(rule.apply('c', 2, total: 3), '第1话');
      // 不知道总数时按升序（与旧行为一致）
      expect(rule.apply('a', 0), '第1话');
    });

    test('递减也遵守补零', () {
      const padded = CollectionRenameRule(
        replacement: '第{n}话',
        padWidth: 2,
        descending: true,
      );
      expect(padded.apply('x', 0, total: 3), '第03话');

      const tail = CollectionRenameRule(
        replacement: '卷{n}',
        descending: true,
      );
      expect(tail.apply('x', 0, total: 3), '卷3');
    });

    test('预览带方向：递减时第一条显示最大号', () {
      const rule = CollectionRenameRule(
        replacement: '第{n}话',
        descending: true,
      );
      expect(
        ymRenamePreviewLine('第1话', rule, total: 3),
        '第1话 → 第3话',
      );
    });
  });

  group('名字序号', () {
    test('首个整数：ASCII / 全角 / 没有', () {
      expect(ymNameNumber('第12话'), 12);
      expect(ymNameNumber('第12话-2'), 12);
      expect(ymNameNumber('第１２话'), 12);
      expect(ymNameNumber('番外'), isNull);
      expect(ymNameNumber(''), isNull);
    });

    test('排序：数值升序，无数字的排末尾并保持原相对次序，同值保持原序', () {
      final sorted = ymSortEntriesByNumber(const <CollectionEntry>[
        CollectionEntry(tid: 'a', title: '第3话'),
        CollectionEntry(tid: 'b', title: '番外'),
        CollectionEntry(tid: 'c', title: '第1话'),
        CollectionEntry(tid: 'd', title: '第1话-2'),
        CollectionEntry(tid: 'e', title: '作者贺图'),
      ]);
      expect(sorted.map((e) => e.tid), <String>['c', 'd', 'a', 'b', 'e']);
    });

    test('递减只反转有数字部分：沉底与同数兜底都不变', () {
      final sorted = ymSortEntriesByNumber(
        const <CollectionEntry>[
          CollectionEntry(tid: 'a', title: '第3话'),
          CollectionEntry(tid: 'b', title: '番外'),
          CollectionEntry(tid: 'c', title: '第1话'),
          CollectionEntry(tid: 'd', title: '第1话-2'),
          CollectionEntry(tid: 'e', title: '作者贺图'),
        ],
        descending: true,
      );
      expect(sorted.map((e) => e.tid), <String>['a', 'c', 'd', 'b', 'e']);
    });
  });

  group('新条目位置', () {
    test('默认末尾；设成最前后本地往返还是最前', () async {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      expect(store.byId(c.id)!.newEntryAtFront, isFalse);

      store.setInfo(
        c.id,
        name: '甲',
        intro: '',
        kind: '',
        newEntryAtFront: true,
      );
      await ForumCollectionStore.saveNow();

      ForumCollectionStore.resetForTest(file: saveFile);
      await ForumCollectionStore.load();
      expect(ForumCollectionStore.instance.byId(c.id)!.newEntryAtFront, isTrue);
    });

    test('addEntry 跟随设置：末尾 / 最前', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      store.addEntry(collectionId: c.id, tid: '1');
      store.addEntry(collectionId: c.id, tid: '2');
      expect(store.byId(c.id)!.flatEntries.map((e) => e.tid), <String>['1', '2']);

      store.setInfo(c.id, name: '甲', intro: '', kind: '', newEntryAtFront: true);
      store.addEntry(collectionId: c.id, tid: '3');
      expect(
        store.byId(c.id)!.flatEntries.map((e) => e.tid),
        <String>['3', '1', '2'],
      );
    });

    test('批量加最前整块插入，批内顺序不倒', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      final g = store.byId(c.id)!.groups.first.id;
      store.addEntry(collectionId: c.id, tid: 'old');
      store.setInfo(c.id, name: '甲', intro: '', kind: '', newEntryAtFront: true);

      final added = store.addEntries(
        collectionId: c.id,
        groupId: g,
        entries: const <CollectionEntry>[
          CollectionEntry(tid: 'a', title: 'a'),
          CollectionEntry(tid: 'b', title: 'b'),
          CollectionEntry(tid: 'c', title: 'c'),
          CollectionEntry(tid: 'old', title: '重复'),
        ],
      );
      expect(added, 3);
      expect(
        store.byId(c.id)!.flatEntries.map((e) => e.tid),
        <String>['a', 'b', 'c', 'old'],
      );
    });

    test('moveEntry 不受追加位置影响：移动仍落目标组末尾', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      final g1 = store.byId(c.id)!.groups.first.id;
      final g2 = store.addGroup(c.id, '番外')!;
      store.setInfo(c.id, name: '甲', intro: '', kind: '', newEntryAtFront: true);
      store.addEntry(collectionId: c.id, tid: '1', groupId: g1);
      store.addEntry(collectionId: c.id, tid: '2', groupId: g2);
      store.addEntry(collectionId: c.id, tid: '3', groupId: g2);

      store.moveEntry(collectionId: c.id, tid: '1', toGroupId: g2);
      expect(
        store.byId(c.id)!.groups.last.entries.map((e) => e.tid),
        <String>['3', '2', '1'],
      );
    });
  });

  group('更新源', () {
    test('源与指纹本地往返；导出内容里不出现', () async {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      store.setUpdateSource(c.id, '532897');
      store.advanceSourceFingerprint(c.id, 'abc123');
      await ForumCollectionStore.saveNow();

      ForumCollectionStore.resetForTest(file: saveFile);
      await ForumCollectionStore.load();
      final loaded = ForumCollectionStore.instance.byId(c.id)!;
      expect(loaded.updateSourceTid, '532897');
      expect(loaded.sourceFingerprint, 'abc123');

      final exported = const YamiboCollectionCodec().encode(loaded);
      expect(exported.containsKey('updateSourceTid'), isFalse);
      expect(exported.containsKey('sourceFingerprint'), isFalse);
    });

    test('清空源 = 退订', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      store.setUpdateSource(c.id, '532897');
      store.setUpdateSource(c.id, '');
      expect(store.byId(c.id)!.updateSourceTid, isEmpty);
    });

    test('登记源与指纹前移都不改 updatedAt（不让合集跳位）', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      final before = store.byId(c.id)!.updatedAt;
      store.setUpdateSource(c.id, '532897');
      store.advanceSourceFingerprint(c.id, 'abc123');
      expect(store.byId(c.id)!.updatedAt, before);
    });
  });

  group('条目右位文案', () {
    test('普通帖子用楼层：读到 N 楼 / 读到第 N 页；其余四态不变', () {
      final store = ForumCollectionStore.instance;
      final tracks = ForumTrackStore.instance;
      final c = store.createCollection(name: '甲');
      for (var i = 1; i <= 6; i++) {
        store.addEntry(collectionId: c.id, tid: '$i');
      }
      tracks.recordRead(tid: '1', pid: 'p1', floor: 12, page: 3);
      tracks.recordRead(tid: '2', pid: 'p2', floor: 0, page: 3);
      tracks.recordReaderProgress(
        tid: '3',
        tocPid: 't3',
        tocIndex: 0,
        tocTitle: '第三章',
        percent: 0.5,
      );
      tracks.recordReaderProgress(
        tid: '4',
        tocPid: 't4',
        tocIndex: 0,
        tocTitle: '第四章',
        percent: 1,
      );
      store.replaceInvalid(c.id, <String>{'5'});

      final summary = CollectionSummary.of(store.byId(c.id)!);
      expect(summary.stateText('1'), '读到 12 楼');
      expect(summary.stateText('2'), '读到第 3 页');
      expect(summary.stateText('3'), '读到 50%');
      expect(summary.stateText('4'), '已看完');
      expect(summary.stateText('5'), '失效');
      expect(summary.stateText('6'), '未读');
    });
  });

  group('批量提交', () {
    test('applyEdit 一次写回组顺序 / 组名 / 条目顺序 / 条目名', () {
      final store = ForumCollectionStore.instance;
      final c = store.createCollection(name: '甲');
      final g1 = store.byId(c.id)!.groups.first.id;
      final g2 = store.addGroup(c.id, '番外')!;
      store.addEntry(collectionId: c.id, tid: '1', title: '第1话', groupId: g1);
      store.addEntry(collectionId: c.id, tid: '2', title: '第2话', groupId: g1);

      store.applyEdit(c.id, <CollectionGroup>[
        CollectionGroup(id: g2, name: '番外', entries: const <CollectionEntry>[
          CollectionEntry(tid: '2', title: '第二话'),
        ]),
        CollectionGroup(id: g1, name: '正篇', entries: const <CollectionEntry>[
          CollectionEntry(tid: '1', title: '第一话'),
        ]),
      ]);

      final after = store.byId(c.id)!;
      expect(after.groups.map((g) => g.id), <String>[g2, g1]);
      expect(after.groups.first.name, '番外');
      expect(after.flatEntries.map((e) => e.tid), <String>['2', '1']);
      expect(after.flatEntries.first.title, '第二话');
    });

    test('removeEntries 批量移出只动结构', () {
      final store = ForumCollectionStore.instance;
      final tracks = ForumTrackStore.instance;
      final c = store.createCollection(name: '甲');
      store.addEntry(collectionId: c.id, tid: '1', title: 'a');
      store.addEntry(collectionId: c.id, tid: '2', title: 'b');
      tracks.track(tid: '1', title: '帖子甲');

      store.removeEntries(c.id, <String>{'1'});
      expect(store.byId(c.id)!.flatEntries.map((e) => e.tid), <String>['2']);
      expect(tracks.isTracked('1'), isTrue);
    });
  });

  group('封面', () {
    test('首图取值：先首楼，首楼没图按楼层往后找，跳掉空串', () {
      final posts = <ForumPost>[
        ForumPost(pid: 'b', floor: 2, images: const <String>['/img/2.jpg']),
        ForumPost(pid: 'a', floor: 1, images: const <String>['', '  ']),
      ];
      expect(ymFirstImageUrl(posts), '/img/2.jpg');
      expect(
        ymFirstImageUrl(<ForumPost>[
          ForumPost(pid: 'a', floor: 1, images: const <String>[' /img/1.jpg ']),
          ForumPost(pid: 'b', floor: 2, images: const <String>['/img/2.jpg']),
        ]),
        '/img/1.jpg',
      );
      expect(ymFirstImageUrl(const <ForumPost>[]), '');
    });

    test('封面落盘 / 读回 / 删除', () async {
      final dir = Directory.systemTemp.createTempSync('ym_collection_cover');
      YmCache.resetForTest(dir: dir);
      expect(YmCache.instance.peekCollectionCover('c1'), isNull);

      await YmCache.instance.writeCollectionCover('c1', <int>[1, 2, 3]);
      expect(YmCache.instance.peekCollectionCover('c1'), isNotNull);

      await YmCache.instance.deleteCollectionCover('c1');
      expect(YmCache.instance.peekCollectionCover('c1'), isNull);

      YmCache.resetForTest();
      dir.deleteSync(recursive: true);
    });
  });

  group('改名预设与预览', () {
    test('修剪型预设：只留第N话 / 去掉话号 / 去掉【】前缀', () {
      CollectionRenamePreset preset(String label) =>
          kCollectionRenamePresets.firstWhere((p) => p.label == label);

      // 只留第N话：去掉标签与尾注，话号原值保留（不重编号）
      final keep = preset('只留第N话').rule;
      expect(keep.apply('【汉化组】若能成为你 第7话 转', 0), '第7话');
      expect(keep.apply('「书名」第12話　完', 3), '第12話', reason: '序号不参与');
      expect(keep.apply('第03话', 5), '第03话', reason: '原补零写法照旧');
      expect(keep.apply('【第8话】某某', 1), '第8话', reason: '方括号一起吃掉');
      expect(keep.apply('序章', 2), '序章', reason: '没有话号就原样不动');

      expect(preset('去掉话号').rule.apply('作品名 第7话', 0), '作品名');
      expect(preset('去掉【】前缀').rule.apply('【和菓子】第7话', 0), '第7话');
    });

    test('加缀型预设：原名一字不动，前后补号', () {
      CollectionRenamePreset preset(String label) =>
          kCollectionRenamePresets.firstWhere((p) => p.label == label);

      final before = preset('前面加序号').rule;
      expect(before.apply('第7话 转', 0), '1第7话 转');
      expect(before.apply('第7话 转', 9), '10第7话 转');

      final after = preset('后面加序号').rule;
      expect(after.apply('第7话 转', 0), '第7话 转1');
      expect(after.apply('第7话 转', 9), '第7话 转10');
    });

    test('覆盖型预设：第N话 / 纯编号（补零靠开始数字的写法）', () {
      CollectionRenamePreset preset(String label) =>
          kCollectionRenamePresets.firstWhere((p) => p.label == label);

      expect(preset('第N话').rule.apply('第7话', 0), '第1话');
      expect(preset('纯编号').rule.apply('第7话', 0), '1');
      expect(preset('纯编号').startText, '1');
      // 补零不需要单独预设：开始数字写 01 即可
      const padded = CollectionRenameRule(replacement: '第{n}话', padWidth: 2);
      expect(padded.apply('第7话', 0), '第01话');
    });

    test('只删不换也算可用（替换为空但有匹配段）', () {
      const rule = CollectionRenameRule(pattern: r'第\d+话');
      expect(rule.isUsable, isTrue);
      expect(rule.apply('第7话 番外', 0), ' 番外');
      // 两方面都空才不可用
      expect(const CollectionRenameRule().isUsable, isFalse);
    });

    test('预览：只给第一条的「原名 → 新名」', () {
      const rule = CollectionRenameRule(replacement: '第{n}话', padWidth: 2);
      expect(
        ymRenamePreviewLine('很长很长的一个标题 第7话', rule),
        '很长很长的一个标题 第7话 → 第01话',
      );
      // 规则不可用就没有预览
      expect(ymRenamePreviewLine('第1话', const CollectionRenameRule()), '');
    });

    test('预览：空名字显示成（空）', () {
      const rule = CollectionRenameRule(replacement: '第{n}话');
      expect(ymRenamePreviewLine('', rule), '（空） → 第1话');
    });
  });
}
