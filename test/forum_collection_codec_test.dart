// 合集导出格式 v3 与「检查更新」纯函数回归。
// 只断言格式契约与规则判定，不碰观感数值。
import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_flutter/data/forum/forum_collection.dart';

const YamiboCollectionCodec _codec = YamiboCollectionCodec();

Map<String, Object?> _v3Sample() => <String, Object?>{
      'schema': 'yamibo.collection/3',
      'name': '若能成为你',
      'kind': '漫画',
      'intro': '',
      'coverTid': '579458',
      'source': <String, Object?>{'credit': ''},
      'groups': <Object?>[
        <String, Object?>{
          'name': '正篇',
          'entries': <Object?>[
            <String, Object?>{'tid': '579457', 'title': '第7话'},
          ],
        },
        <String, Object?>{
          'name': '番外',
          'entries': <Object?>[
            <String, Object?>{'tid': '579500', 'title': '番外1'},
          ],
        },
      ],
      'updateRules': <Object?>[
        <String, Object?>{
          'keyword': '若能成为你',
          'exclude': <Object?>['番外'],
          'author': '',
          'chaptersOnly': true,
          'targetGroup': '正篇',
        },
      ],
    };

void main() {
  group('v3 写出', () {
    test('schema / kind / updateRules 永远出现，空也显式写', () {
      final json = _codec.encode(const Collection(id: 'c1', name: '甲'));
      expect(json['schema'], 'yamibo.collection/3');
      expect(json['kind'], '');
      expect(json['newEntryAtFront'], isFalse, reason: 'false 也显式写，缺字段只表示旧格式');
      expect(json['updateRules'], isEmpty);
      expect(json.containsKey('lastCheckedAt'), isFalse);
      expect(json.containsKey('updateEnabled'), isFalse);
    });

    test('更新源与来源指纹永不进导出（导入方从空开始）', () {
      final json = _codec.encode(const Collection(
        id: 'c1',
        name: '甲',
        updateSourceTid: '532897',
        sourceFingerprint: 'abc123',
      ));
      expect(json.containsKey('updateSourceTid'), isFalse);
      expect(json.containsKey('sourceFingerprint'), isFalse);
    });

    test('规则的 targetGroup 是组名而不是本机组 id', () {
      const c = Collection(
        id: 'c1',
        name: '甲',
        groups: <CollectionGroup>[
          CollectionGroup(id: 'g1', name: '正篇'),
        ],
        updateRules: <UpdateRule>[
          UpdateRule(keyword: '甲', targetGroupId: 'g1'),
        ],
      );
      final rule = ((_codec.encode(c)['updateRules'] as List<Object?>).single)
          as Map<String, Object?>;
      expect(rule['targetGroup'], '正篇');
      expect(rule.containsKey('targetGroupId'), isFalse);
      expect(rule['author'], '');
      expect(rule.containsKey('authorName'), isFalse);
    });

    test('规则指向的组已经删了 → 导出成空组名（导入方落第一个组）', () {
      const c = Collection(
        id: 'c1',
        name: '甲',
        groups: <CollectionGroup>[CollectionGroup(id: 'g1', name: '正篇')],
        updateRules: <UpdateRule>[
          UpdateRule(keyword: '甲', targetGroupId: 'gone'),
        ],
      );
      final rule = ((_codec.encode(c)['updateRules'] as List<Object?>).single)
          as Map<String, Object?>;
      expect(rule['targetGroup'], '');
    });
  });

  group('三档读端', () {
    test('v3：规则按组名还原，kind 读回', () {
      final c = _codec.decode(_v3Sample());
      expect(c.kind, '漫画');
      expect(c.updateRules.single.keyword, '若能成为你');
      expect(c.updateRules.single.exclude, <String>['番外']);
      expect(c.updateRules.single.chaptersOnly, isTrue);
      expect(c.updateRules.single.targetGroupId, c.groups.first.id);
      expect(YamiboCollectionCodec.legacyDecoded, isFalse);
    });

    test('v3：targetGroup 为空串 → 第一个组', () {
      final json = _v3Sample();
      ((json['updateRules'] as List<Object?>).single
          as Map<String, Object?>)['targetGroup'] = '';
      final c = _codec.decode(json);
      expect(c.updateRules.single.targetGroupId, c.groups.first.id);
    });

    test('v3：找不到同名组 → null（运行期落到第一个组）', () {
      final json = _v3Sample();
      ((json['updateRules'] as List<Object?>).single
          as Map<String, Object?>)['targetGroup'] = '不存在的组';
      final c = _codec.decode(json);
      expect(c.updateRules.single.targetGroupId, isNull);
    });

    test('同名组有多个时取第一个', () {
      final json = _v3Sample();
      json['groups'] = <Object?>[
        <String, Object?>{
          'name': '正篇',
          'entries': <Object?>[
            <String, Object?>{'tid': '1', 'title': 'a'},
          ],
        },
        <String, Object?>{
          'name': '正篇',
          'entries': <Object?>[
            <String, Object?>{'tid': '2', 'title': 'b'},
          ],
        },
      ];
      final c = _codec.decode(json);
      expect(c.updateRules.single.targetGroupId, c.groups.first.id);
    });

    test('v3：新条目位置随导出往返', () {
      final json = _v3Sample();
      json['newEntryAtFront'] = true;
      final c = _codec.decode(json);
      expect(c.newEntryAtFront, isTrue);
      final again = _codec.encode(c);
      expect(again['newEntryAtFront'], isTrue);
      expect(_codec.decode(again).newEntryAtFront, isTrue);
    });

    test('v3：导入不读源字段，导进来的合集从「没有源」开始', () {
      final json = _v3Sample();
      json['updateSourceTid'] = '532897';
      json['sourceFingerprint'] = 'abc123';
      final c = _codec.decode(json);
      expect(c.updateSourceTid, isEmpty);
      expect(c.sourceFingerprint, isEmpty);
    });

    test('v2：条目照读，规则与类型为空，且算旧格式', () {
      final c = _codec.decode(<String, Object?>{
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
      });
      expect(c.flatEntries.single.tid, '1');
      expect(c.updateRules, isEmpty);
      expect(c.kind, '');
      expect(c.newEntryAtFront, isFalse, reason: '旧格式没有这个字段，按默认末尾');
      expect(YamiboCollectionCodec.legacyDecoded, isTrue,
          reason: 'v2 的规则是空的，用户会以为丢数据，要提示「格式比较旧」');
    });

    test('v1：顶层 entries 平铺，规则与类型为空', () {
      final c = _codec.decode(<String, Object?>{
        'name': '旧',
        'entries': <Object?>[
          <String, Object?>{'tid': '1', 'title': 'a'},
        ],
      });
      expect(c.groups.single.isUnnamed, isTrue);
      expect(c.updateRules, isEmpty);
      expect(YamiboCollectionCodec.legacyDecoded, isTrue);
    });
  });

  group('v3 往返', () {
    test('encode → decode → encode 逐字段相等（含规则顺序与 exclude 顺序）', () {
      const c = Collection(
        id: 'c1',
        name: '甲',
        kind: '漫画',
        groups: <CollectionGroup>[
          CollectionGroup(
            id: 'g1',
            name: '正篇',
            entries: <CollectionEntry>[
              CollectionEntry(tid: '1', title: '第1话'),
            ],
          ),
          CollectionGroup(id: 'g2', name: '番外'),
        ],
        updateRules: <UpdateRule>[
          UpdateRule(
            keyword: '甲',
            exclude: <String>['番外', '公告'],
            authorName: 'ろここ',
            chaptersOnly: false,
            targetGroupId: 'g2',
          ),
          UpdateRule(keyword: '乙', targetGroupId: 'g1'),
        ],
      );
      final once = _codec.encode(c);
      final twice = _codec.encode(_codec.decode(once));
      expect(twice, equals(once));
      expect((twice['updateRules'] as List<Object?>).length, 2);
    });

    test('未知类型原样保留，不清洗', () {
      final json = _v3Sample();
      json['kind'] = '广播剧';
      final once = _codec.encode(_codec.decode(json));
      expect(once['kind'], '广播剧');
    });
  });
}
