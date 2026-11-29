// 搜索节流：冷却窗口 / retryAfter 取整 / 串行占位 / 跨实例持久化。
//
// 只断言协议与计算：不测「界面显示什么」，那是页面测试的事。
import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_flutter/data/forum/forum_search_rate.dart';

/// 内存版时间戳存储（真机走 `forum_search_state.json`）。
class _MemStore implements ForumSearchStateStore {
  int? lastAt;
  int writes = 0;

  @override
  Future<int?> readLastAt() async => lastAt;

  @override
  Future<void> writeLastAt(int ms) async {
    lastAt = ms;
    writes += 1;
  }
}

void main() {
  test('没有记录 ⇒ 立刻可搜', () async {
    final rate = ForumSearchRate(store: _MemStore(), clock: () => DateTime(2026));
    expect(await rate.retryAfterSeconds(), 0);
  });

  test('刚搜过 ⇒ 还要等 11 秒（10.5s 向上取整）', () async {
    final store = _MemStore();
    var now = DateTime(2026, 1, 1, 12, 0, 0);
    final rate = ForumSearchRate(store: store, clock: () => now);
    expect(await rate.begin(), isTrue);
    rate.end();
    expect(await rate.retryAfterSeconds(), 11);
    // 时间戳落了盘（跨重启有效的凭据就是它）
    expect(store.lastAt, now.millisecondsSinceEpoch);

    now = now.add(const Duration(seconds: 10));
    expect(await rate.retryAfterSeconds(), 1);

    now = now.add(const Duration(milliseconds: 600));
    expect(await rate.retryAfterSeconds(), 0);
  });

  test('串行：有搜索在跑时 begin 返回 false，且不会显示「等 0 秒」', () async {
    var now = DateTime(2026, 1, 1, 12, 0, 0);
    final rate = ForumSearchRate(store: _MemStore(), clock: () => now);
    expect(await rate.begin(), isTrue);
    expect(await rate.begin(), isFalse);
    expect(await rate.retryAfterSeconds(), greaterThan(0));

    rate.end();
    // 冷却仍在，但位子已经放开了
    expect(await rate.retryAfterSeconds(), greaterThan(0));
    now = now.add(const Duration(seconds: 11));
    expect(await rate.begin(), isTrue);
  });

  test('跨实例：新实例读同一份记录，冷却不重置', () async {
    final store = _MemStore();
    final now = DateTime(2026, 1, 1, 12, 0, 0);
    final first = ForumSearchRate(store: store, clock: () => now);
    await first.begin();
    first.end();

    final second = ForumSearchRate(store: store, clock: () => now);
    expect(await second.retryAfterSeconds(), 11);
  });

  test('默认冷却就是 10.5 秒', () {
    expect(ForumSearchRate.defaultCooldown.inMilliseconds, 10500);
  });
}
