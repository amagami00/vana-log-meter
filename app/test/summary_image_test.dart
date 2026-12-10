import 'package:flutter_test/flutter_test.dart';
import 'package:vana_log_core/vana_log_core.dart';
import 'package:vana_log_meter/src/actor_detail.dart';
import 'package:vana_log_meter/src/summary_columns.dart';
import 'package:vana_log_meter/src/summary_image.dart';

import '../../packages/vana_log_core/test/helpers.dart';

List<CombatEvent> feed(List<(String, int, int)> lines) {
  final p = CombatParser();
  var n = 0;
  return [
    for (final (text, mode, msg) in lines) ...p.add(logLine(text, mode: mode, msg: msg, line: ++n)),
  ];
}

void main() {
  final events = feed([
    ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 1),
    ('Bobの攻撃→Goblinに、50ダメージ。', 0x19, 2),
  ]);
  final roster = Roster()..addAll(events);
  final summaries = summarize(events, roster);

  test('値が何もない列は省き、名前・与ダメージ・割合・DPS は残す', () {
    final t = summaryImageTable(summaries, (n) => n == 'Alice' ? 'PC #1' : n);
    expect(t.header.take(4), ['名前', '与ダメージ', '割合', 'DPS']);
    expect(t.header, contains('通常攻撃'));
    expect(t.header, isNot(contains('魔法')));
    expect(t.header, isNot(contains('MB')));
    expect(t.numeric.first, isFalse);
    expect(t.rows.first.take(4), ['PC #1', '100', '66.7%', '–']);
    expect(t.rows.every((r) => r.length == t.header.length), isTrue);
  });

  test('被ダメージ・撃破・戦闘不能は値があれば見出しと同じ位置に出す', () {
    final ev = feed([
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 1),
      ('Goblinの攻撃→Aliceに、40ダメージ。', 0x20, 2),
      ('Aliceは、Goblinを倒した。', 0x14, 3),
    ]);
    final t = summaryImageTable(summarize(ev, Roster()..addAll(ev)), (n) => n);
    final row = t.rows.single;
    expect(row[t.header.indexOf('被ダメージ')], '40');
    expect(row[t.header.indexOf('撃破')], '1');
    expect(t.header, isNot(contains('戦闘不能')));
  });

  test('列の定義は TSV の見出しと同じ並び', () {
    expect([for (final c in summaryTableColumns) c.title], summaryColumns);
  });

  test('設定画面の分類は、隠せない列以外のすべての列を並び順どおりに含む', () {
    expect(
      [for (final (_, titles) in summaryColumnGroups) ...titles],
      [
        for (final c in summaryTableColumns)
          if (!fixedSummaryColumns.contains(c.title)) c.title,
      ],
    );
  });

  test('設定で隠した列は画像から外し、名前と与ダメージは隠せない', () {
    final t = summaryImageTable(summaries, (n) => n, hidden: {'割合', '通常攻撃', '名前', '与ダメージ'});
    expect(t.header.take(3), ['名前', '与ダメージ', 'DPS']);
    expect(t.header, isNot(contains('通常攻撃')));
    expect(t.rows.first.take(2), ['Alice', '100']);
    expect(t.rows.every((r) => r.length == t.header.length), isTrue);
  });

  test('見出しは選んだ敵と戦闘時間・人数', () {
    expect(summaryImageTitle(const []), 'すべての敵');
    expect(summaryImageTitle(['A', 'B']), 'A、B');
    expect(summaryImageTitle(['A', 'B', 'C', 'D', 'E']), 'A、B、C ほか 2 体');
    expect(summaryImageSubtitle(const Duration(seconds: 75), 3), '戦闘時間 1 分 15 秒　3 人');
    expect(summaryImageSubtitle(Duration.zero, 1), '1 人');
  });

  test('PNG に描く', () async {
    final png = await renderSummaryImage(
      summaryImageTable(summaries, (n) => n),
      title: 'Goblin',
      subtitle: '2 人',
    );
    expect(png.take(8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  });

  group('選んだ人の詳細のコピー', () {
    final ev = feed([
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 1),
      ('Aliceは、Fooの構え。', 0x14, 2),
      ('Aliceは、Fooを実行。', 0x14, 3),
      ('→Goblinに、1000ダメージ。', 0x14, 3),
      ('AliceのBarが発動。', 0x14, 4),
      ('→マジックバースト！Goblinに、500ダメージ。', 0x14, 4),
    ]);
    final alice = summarize(ev, Roster()..addAll(ev)).single;
    final sections = actorDetailSections(alice, total: 1600, time: const Duration(seconds: 75));

    test('テキストは見出し・項目・内訳・種類ごとの表を含む', () {
      final t = actorDetailText('PC #1（Goblin）', sections);
      final lines = t.split('\n');
      expect(lines.first, 'PC #1（Goblin）');
      expect(lines, contains('■ 総合'));
      expect(lines, contains('与ダメージ: 1,600'));
      expect(lines, contains('戦闘時間: 1 分 15 秒'));
      expect(lines, contains('通常攻撃: 100（6.3%）'));
      expect(lines, contains('・Foo: 回数 1 / 命中率 100.0% / 平均 1,000 / 最大 1,000'));
      // MB だけの魔法は「マジックバースト」の表に出し、「魔法（通常）」の表には出さない
      final bar = lines.indexOf('・Bar: 回数 1 / 平均 500 / 最大 500');
      final mb = lines.indexOf('■ マジックバースト');
      expect(mb, greaterThan(lines.indexOf('■ 魔法（通常）')));
      expect(lines.indexOf('■ 魔法（通常）'), greaterThan(0));
      expect(bar, greaterThan(mb));
      expect(lines.where((l) => l.startsWith('・Bar')), hasLength(1));
      expect(t, isNot(contains('遠隔攻撃'))); // 遠隔を使っていなければ区切りごと出さない
    });

    test('画像は PNG に描く', () async {
      final png = await renderActorDetailImage(sections, title: 'PC #1', subtitle: 'Goblin');
      expect(png.take(8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    });
  });
}
