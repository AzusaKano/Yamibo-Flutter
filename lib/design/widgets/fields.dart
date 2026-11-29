import 'package:flutter/material.dart';

import '../pressable.dart';
import '../text_scale.dart';
import '../theme.dart';
import '../tokens.dart';

/// 可点选择壳：**外观与输入框完全一致**，本身不接收输入，点一下弹选择。
///
/// 口径抄资产 `SlatePickerField` / `_PickShell`（`controls/fields.dart:178-300`）：
/// 46 定高 / 横向 14 / `inputOnCard` / `ctrl` 圆角 / 14 号字（空值走 `text2`）/
/// 按压 `neutral`（换底 + 缩 .96，不出涟漪）/ 字号钳到 1.5 倍。
///
/// [trailing] 是宿主扩展槽，资产件没有这一位：合集规则弹层的「追加到」用它放一枚
/// 下箭头（例外 EU-1，见 `docs/合集-检查更新-资产核对-2026-11-29.md`）。
class YmPickerField extends StatelessWidget {
  const YmPickerField({
    super.key,
    required this.value,
    this.placeholder = '选择…',
    this.onTap,
    this.enabled = true,
    this.trailing,
    this.semanticLabel,
  });

  /// 已选项的显示文字。空串走 [placeholder]。
  final String value;
  final String placeholder;
  final VoidCallback? onTap;
  final bool enabled;
  final Widget? trailing;

  /// 覆盖读屏文案。不传时退化为「占位 或 已选值」。
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final c = YmScope.of(context).colors;
    final empty = value.trim().isEmpty;
    return YmPressable(
      kind: YmPressKind.neutral,
      baseColor: c.inputOnCard,
      radius: BorderRadius.circular(YmRadius.ctrl),
      onTap: enabled ? onTap : null,
      semanticLabel: semanticLabel ?? (empty ? placeholder : value),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 46),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: YmTextScale.clampFixed(
                    child: Text(
                      empty ? placeholder : value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      // 与同屏的 YmSheetInput 取同一个字（14 / 1.3），两个盒子才真的同形。
                      style: TextStyle(
                        fontSize: YmFont.body14,
                        height: 1.3,
                        color: empty ? c.text2 : c.text,
                      ),
                    ),
                  ),
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 8),
                trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}
