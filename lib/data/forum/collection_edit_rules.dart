import 'forum_collection.dart';

/// 批量改名规则：正则匹配 + 替换模板，模板里可用 `{n}` 表序号、
/// 用 `$1` / `${1}` 表正则捕获组。
///
/// 三种用法：
/// - **正则替换**（[pattern] 非空）：对名字做正则全量替换，模板里的 `{n}` 展开成序号。
///   例：`第(\d+)话` → `第{n}话`，把选中项按顺序重编号。
/// - **整名重设**（[pattern] 为空，模板含 `{n}`）：`第{n}话` 直接成为新名字。
/// - **参考图式拼接**（[pattern] 为空，模板不含 `{n}`）：模板当固定名称，
///   序号按 [numberBefore] 拼在名字之前或之后。
///
/// 序号宽度跟着 [startNumber] 的写法走：写 `1` 得 1、2、3；写 `01` 得 01、02、03。
class CollectionRenameRule {
  const CollectionRenameRule({
    this.pattern = '',
    this.replacement = '',
    this.startNumber = 1,
    this.numberBefore = false,
    this.padWidth = 0,
  });

  /// 正则表达式，空串 = 不做匹配、走「整名」两种用法。
  final String pattern;

  /// 替换模板。支持 `{n}`（序号）与正则捕获组。
  final String replacement;

  final int startNumber;

  /// 序号拼在名字之前（`1第话`）还是之后（`第话1`）。仅在拼接用法里生效。
  final bool numberBefore;

  /// 序号最小位数（补零）。0 = 跟 [startNumber] 的位数走。
  /// 界面把「开始数字」框里键入的字符数传进来，所以写 `01` 就得到 01、02。
  final int padWidth;

  /// 正则是否合法。空串也算合法。
  bool get patternValid {
    if (pattern.isEmpty) return true;
    try {
      RegExp(pattern);
      return true;
    } on FormatException {
      return false;
    }
  }

  /// 可用条件：正则合法，并且「要么有替换内容，要么有匹配段」。
  /// 匹配非空 + 替换为空 = 把匹配到的部分删掉，这是常用操作（去前缀、去话号）。
  bool get isUsable =>
      patternValid && (replacement.isNotEmpty || pattern.isNotEmpty);

  /// 序号从 [startNumber] 起，宽度取 [startNumber] 的十进制位数。
  String numberText(int index) {
    final value = startNumber + index;
    final width =
        padWidth > 0 ? padWidth : startNumber.abs().toString().length;
    final digits = value.abs().toString().padLeft(width, '0');
    return value < 0 ? '-$digits' : digits;
  }

  /// 把 [name] 按规则改成第 [index] 条（0 起）的新名字。
  ///
  /// 正则不合法或模板为空时原样返回，调用方先用 [isUsable] 判断。
  String apply(String name, int index) {
    if (!isUsable) return name;
    final n = numberText(index);
    if (pattern.isEmpty) {
      if (replacement.contains('{n}')) {
        return replacement.replaceAll('{n}', n);
      }
      return numberBefore ? '$n$replacement' : '$replacement$n';
    }
    // Dart 的 replaceAll 不认 $1，必须走 replaceAllMapped 自己展开捕获组。
    final re = RegExp(pattern);
    final replaced = name.replaceAllMapped(
      re,
      (match) => _expandGroups(replacement, match),
    );
    return replaced.replaceAll('{n}', n);
  }

  /// 展开模板里的 `$1` / `${1}`。
  static String _expandGroups(String template, Match match) {
    var out = template;
    final max = match.groupCount > 9 ? 9 : match.groupCount;
    for (var i = 0; i <= max; i++) {
      final text = match.group(i) ?? '';
      out = out.replaceAll('{\$$i}', text).replaceAll('\$$i', text);
    }
    return out;
  }

  /// 预览：`第1话 → 第01话`，取第一条算。规则不可用时返回空串。
  String preview(String sample) {
    if (!isUsable) return '';
    return '$sample → ${apply(sample, 0)}';
  }
}

/// 常用格式预设：点一下把「匹配 / 替换 / 起始 / 补零」一次填好。
class CollectionRenamePreset {
  const CollectionRenamePreset({
    required this.label,
    this.pattern = '',
    this.replacement = '',
    this.startNumber = 1,
    this.padWidth = 0,
  });

  final String label;
  final String pattern;
  final String replacement;
  final int startNumber;
  final int padWidth;

  CollectionRenameRule get rule => CollectionRenameRule(
        pattern: pattern,
        replacement: replacement,
        startNumber: startNumber,
        padWidth: padWidth,
      );

  /// 「开始数字」框里该填什么：补零位数决定打几个 0。
  String get startText => startNumber
      .toString()
      .padLeft(padWidth > 0 ? padWidth : startNumber.toString().length, '0');
}

/// 预设清单。都是「保留其余文字、只把序号换掉」或「删掉某一段」，
/// 不会吃掉整条名字（整名重设交给「纯编号」那一条，它写明是整名替换）。
const List<CollectionRenamePreset> kCollectionRenamePresets = <CollectionRenamePreset>[
  CollectionRenamePreset(
    label: '第N话',
    pattern: r'第\s*\d+\s*话',
    replacement: '第{n}话',
  ),
  CollectionRenamePreset(
    label: '第NN话（补零）',
    pattern: r'第\s*\d+\s*话',
    replacement: '第{n}话',
    padWidth: 2,
  ),
  CollectionRenamePreset(
    label: '第N章',
    pattern: r'第\s*\d+\s*章',
    replacement: '第{n}章',
  ),
  CollectionRenamePreset(
    label: '纯编号',
    replacement: '{n}',
  ),
  CollectionRenamePreset(
    label: '去掉【】前缀',
    pattern: r'^\s*[\[【][^\]】]*[\]】]\s*',
  ),
  CollectionRenamePreset(
    label: '去掉话号',
    pattern: r'\s*第\s*\d+\s*话',
  ),
];

/// 预览：把前 [limit] 条样本按规则算一遍，多出来的给一句「还有 N 条」。
///
/// 样本是「当前显示名」，空串按「（空）」占位，免得预览里出现一个空箭头。
List<String> ymRenamePreview(
  List<String> samples,
  CollectionRenameRule rule, {
  int limit = 3,
}) {
  if (samples.isEmpty || !rule.isUsable) return const <String>[];
  final shown = samples.length < limit ? samples.length : limit;
  final lines = <String>[
    for (var i = 0; i < shown; i++)
      '${samples[i].isEmpty ? '（空）' : samples[i]} → '
          '${rule.apply(samples[i], i).isEmpty ? '（空）' : rule.apply(samples[i], i)}',
  ];
  if (samples.length > shown) {
    lines.add('…还有 ${samples.length - shown} 条');
  }
  return lines;
}

/// 名字里的首个整数：`第12话` → 12，`第12话-2` → 12，`番外` → null。
///
/// 只认 ASCII 数字与全角数字（站点标题里两种都常见）。
int? ymNameNumber(String name) {
  final ascii = RegExp(r'\d+').firstMatch(name);
  if (ascii != null) return int.tryParse(ascii.group(0)!);
  final fullWidth = RegExp(r'[０-９]+').firstMatch(name);
  if (fullWidth != null) {
    final converted = fullWidth
        .group(0)!
        .split('')
        .map((ch) => String.fromCharCode(ch.codeUnitAt(0) - 0xFEE0))
        .join();
    return int.tryParse(converted);
  }
  return null;
}

/// 按名字里的首个整数升序重排；解析不出数字的排末尾，**保持它们原有的相对次序**。
///
/// 只在调用方给的这一批里排（选中范围），不碰其他条目。
List<CollectionEntry> ymSortEntriesByNumber(List<CollectionEntry> entries) {
  final indexed = <(int, int, CollectionEntry)>[];
  final tail = <CollectionEntry>[];
  for (var i = 0; i < entries.length; i++) {
    final e = entries[i];
    final n = ymNameNumber(e.title);
    if (n == null) {
      tail.add(e);
    } else {
      indexed.add((n, i, e));
    }
  }
  // 数值相同按原顺序（Dart 的 sort 不稳定，用原下标兜底，结果才可复现）。
  indexed.sort((a, b) {
    final byNumber = a.$1.compareTo(b.$1);
    return byNumber != 0 ? byNumber : a.$2.compareTo(b.$2);
  });
  return <CollectionEntry>[for (final p in indexed) p.$3, ...tail];
}
