// 合集更新源提取器：识别帖子里分享的 JSON（按内容不按容器）。
// fixture 在测试文件内合成，不联网、不进库。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_flutter/data/forum/forum_collection.dart';
import 'package:yamibo_flutter/data/forum/forum_collection_source.dart';

const YamiboCollectionCodec _codec = YamiboCollectionCodec();

Map<String, Object?> _v3Json({String title = '第1话'}) => <String, Object?>{
      'schema': 'yamibo.collection/3',
      'name': '若能成为你',
      'kind': '漫画',
      'intro': '',
      'coverTid': '1',
      'source': <String, Object?>{'credit': ''},
      'groups': <Object?>[
        <String, Object?>{
          'name': '正篇',
          'entries': <Object?>[
            <String, Object?>{'tid': '1', 'title': title},
          ],
        },
      ],
      'updateRules': <Object?>[],
      'ext': <String, Object?>{},
    };

String _jsonText(Map<String, Object?> json) =>
    const JsonEncoder.withIndent('  ').convert(json);

/// Discuz 纯文本渲染：先转义 & < > "，换行变 <br>。
String _escaped(String text) {
  var out = text.replaceAll('&', '&amp;');
  out = out
      .replaceAll('"', '&quot;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
  return out.replaceAll('\n', '<br>');
}

String _thread(String body) => '<!DOCTYPE html><html><body>'
    '<div class="plc cl" id="pid100"><div class="message">$body</div></div>'
    '<div class="plc cl" id="pid101"><div class="message">第二楼纯文字</div></div>'
    '</body></html>';

void main() {
  group('识别', () {
    test('纯文本版：首楼正文还原实体与换行后原样解出', () {
      final json = _v3Json();
      final html = _thread(
        '<i class="pstatus"> 本帖最后由 甲 于 2026-1-1 编辑 </i><br><br>'
        '${_escaped(_jsonText(json))}<br><br>后记文字',
      );
      final text = extractCollectionJson(html);
      expect(text, isNotNull);
      final decoded = _codec.decode(jsonDecode(text!) as Map<String, Object?>);
      expect(decoded.name, '若能成为你');
      expect(decoded.flatEntries.single.tid, '1');
    });

    test('[code] 包裹版走同一条路', () {
      final json = _v3Json();
      final html = _thread(
        '<div class="blockcode"><pre><code>'
        '${_escaped(_jsonText(json))}</code></pre></div>',
      );
      final text = extractCollectionJson(html);
      expect(text, isNotNull);
      expect(
        _codec.decode(jsonDecode(text!) as Map<String, Object?>).name,
        '若能成为你',
      );
    });

    test('引用块里放假 JSON 不误认；真 JSON 在后面才认', () {
      final fake = _escaped('{"schema":"yamibo.collection/3","name":"假"}');
      final real = _escaped(_jsonText(_v3Json()));
      final html = _thread(
        '<div class="quote"><blockquote>$fake</blockquote></div><br>$real',
      );
      final text = extractCollectionJson(html);
      expect(text, isNotNull);
      expect(
        _codec.decode(jsonDecode(text!) as Map<String, Object?>).name,
        '若能成为你',
      );

      final onlyFake = _thread(
        '<div class="quote"><blockquote>$fake</blockquote></div>',
      );
      expect(extractCollectionJson(onlyFake), isNull);
    });

    test('没有标记 / 括号不平衡 → null', () {
      expect(extractCollectionJson(_thread('今天更新了三话，自己去搜')), isNull);
      expect(
        extractCollectionJson(_thread('{"schema":"yamibo.collection/3","name":"甲"')),
        isNull,
      );
      expect(extractCollectionJson('<html>无正文容器</html>'), isNull);
    });

    test('标题里的花括号 / 引号 / 反斜杠不影响平衡扫描', () {
      final title = r'标题 {x} "q" \ end';
      final json = _v3Json(title: title);
      final text = extractCollectionJson(_thread(_escaped(_jsonText(json))));
      expect(text, isNotNull);
      final decoded = _codec.decode(jsonDecode(text!) as Map<String, Object?>);
      expect(decoded.flatEntries.single.title, title);
    });

    test('数字实体也还原', () {
      final text = '&#123;&quot;schema&quot;:&quot;yamibo.collection/3&quot;,'
          '&quot;entries&quot;:&#91;&#123;&quot;tid&quot;:&quot;9&quot;&#125;&#93;&#125;';
      final extracted = extractCollectionJson(_thread(text));
      expect(extracted, isNotNull);
      expect(
        _codec.decode(jsonDecode(extracted!) as Map<String, Object?>)
            .flatEntries
            .single
            .tid,
        '9',
      );
    });

    test('v1 / v2 的旧 JSON 也能提取（解码交给 codec）', () {
      final v2 = <String, Object?>{
        'schema': 'yamibo.collection/2',
        'name': '旧合集',
        'groups': <Object?>[
          <String, Object?>{
            'name': '',
            'entries': <Object?>[
              <String, Object?>{'tid': '7', 'title': '第7话'},
            ],
          },
        ],
      };
      final text = extractCollectionJson(_thread(_escaped(_jsonText(v2))));
      expect(text, isNotNull);
      expect(
        _codec.decode(jsonDecode(text!) as Map<String, Object?>).flatEntries.single.tid,
        '7',
      );
    });
  });

  group('指纹', () {
    test('同一份 JSON 稳定，不受页面其余部分影响', () {
      final text = _jsonText(_v3Json());
      final a = sourceJsonFingerprint(text);
      final b = sourceJsonFingerprint(text);
      expect(a, b);
      expect(a.length, 16);

      // 首楼包裹变了（回复数 / 前后文字），指纹仍相同
      final htmlA = _thread(_escaped(text));
      final htmlB = _thread('<h1>回复 12</h1>${_escaped(text)}');
      expect(
        sourceJsonFingerprint(extractCollectionJson(htmlA)!),
        sourceJsonFingerprint(extractCollectionJson(htmlB)!),
      );
    });

    test('JSON 变了指纹就变', () {
      final a = sourceJsonFingerprint(_jsonText(_v3Json()));
      final b = sourceJsonFingerprint(_jsonText(_v3Json(title: '第2话')));
      expect(a, isNot(b));
    });
  });
}
