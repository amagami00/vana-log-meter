import 'package:test/test.dart';
import 'package:vana_log_core/vana_log_core.dart';

import 'helpers.dart';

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
    ('Aliceの攻撃→Goblinに、ミス。', 0x14, 2),
    ('Aliceの攻撃。クリティカル！', 0x14, 3),
    ('→Goblinに、200ダメージ。', 0x14, 3),
    ('追加ダメージ→Goblinに、30ダメージ。', 0x14, 4),
    ('Aliceは、Fooの構え。', 0x14, 5),
    ('Aliceは、Fooを実行。', 0x14, 6),
    ('→Goblinに、1000ダメージ。', 0x14, 6),
    ('技連携・光→Goblinに、500ダメージ。', 0x14, 7),
    ('Bobの攻撃→Goblinに、50ダメージ。', 0x19, 8),
    ('CarolのBaz→AliceのHPが、300回復。', 0x19, 9),
    ('Goblinの攻撃→Aliceに、40ダメージ。', 0x20, 10),
  ]);
  final roster = Roster()..addAll(events);

  test('味方ごとの集計', () {
    final s = summarize(events, roster);
    expect(s.map((x) => x.name), ['Alice', 'Bob', 'Carol']);
    final a = s.first;
    expect(a.damage, 100 + 200 + 30 + 1000 + 500);
    expect(a.meleeHits, 2);
    expect(a.meleeMisses, 1);
    expect(a.meleeCrits, 1);
    expect(a.accuracy, closeTo(2 / 3, 1e-9));
    expect(a.wsCount, 1);
    expect(a.wsMax, 1000);
    expect(a.addDamage, 30);
    expect(a.scDamage, 500);
    expect(s.last.heal, 300);
  });

  test('遠隔・WS のミスと WS 別の集計。敵で絞っても同じ値になる', () {
    final ev = feed([
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 1),
      ('Aliceの攻撃→Goblinに、140ダメージ。', 0x14, 2),
      ('Aliceの遠隔攻撃→Goblinに、250ダメージ。', 0x14, 3),
      ('Aliceの遠隔攻撃→Goblinに、ミス。', 0x14, 4),
      ('Aliceは、Fooの構え。', 0x14, 5),
      ('Aliceは、Fooを実行。', 0x14, 6),
      ('→Goblinに、1000ダメージ。', 0x14, 6),
      ('Aliceは、Fooの構え。', 0x14, 7),
      ('Aliceは、Fooを実行。', 0x14, 8),
      ('→Goblinに、ミス。', 0x14, 8),
      ('Aliceは、Barの構え。', 0x14, 9),
      ('Aliceは、Barを実行。', 0x14, 10),
      ('→Goblinに、2000ダメージ。', 0x14, 10),
    ]);
    final a = SummaryAccumulator()..add(ev, Roster()..addAll(ev));
    for (final x in [
      a.summaries().single,
      a.summaries(enemies: ['Goblin']).single,
    ]) {
      expect(x.meleeMax, 140);
      expect(x.meleeAverage, 120);
      expect((x.rangedHits, x.rangedMisses, x.rangedDamage, x.rangedMax), (1, 1, 250, 250));
      expect(x.rangedAccuracy, 0.5);
      expect(x.accuracy, 1);
      expect((x.wsCount, x.wsMisses, x.wsDamage), (2, 1, 3000));
      expect(x.wsAttempts, 3); // 回数は外れた分も数える
      expect((x.wsMin, x.wsMax), (1000, 2000)); // 最小は命中した WS だけで見る
      expect(x.wsAccuracy, closeTo(2 / 3, 1e-9));
      final row = summaryToTsv([x]).trimRight().split('\n')[1].split('\t');
      expect(row[summaryColumns.indexOf('WS 回数')], '3');
      expect(row[summaryColumns.indexOf('WS 平均')], '1500'); // 平均は命中した WS で割る
      final foo = x.wsByName['Foo']!;
      expect((foo.count, foo.misses, foo.damage, foo.max), (1, 1, 1000, 1000));
      expect(foo.accuracy, 0.5);
      expect(x.wsByName['Bar']!.average, 2000);
      expect(x.otherDamage, 0);
    }
  });

  test('被ダメージ・撃破・戦闘不能を受けた側・倒した側に数え、敵で絞っても数える', () {
    final ev = feed([
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 1),
      ('Goblinの攻撃→Aliceに、40ダメージ。', 0x20, 2),
      ('Orcの攻撃→Bobに、30ダメージ。', 0x20, 3),
      ('Orcの攻撃→Bobに、ミス。', 0x20, 4),
      ('Aliceは、Goblinを倒した。', 0x14, 5),
      ('Orcは、Bobを倒した。', 0x20, 6),
    ]);
    final a = SummaryAccumulator()..add(ev, Roster()..addAll(ev));
    ActorSummary by(List<ActorSummary> l, String n) => l.firstWhere((s) => s.name == n);
    final all = a.summaries();
    expect([for (final s in all) s.name], ['Alice', 'Bob']);
    expect(
      (by(all, 'Alice').damageTaken, by(all, 'Alice').defeats, by(all, 'Alice').deaths),
      (40, 1, 0),
    );
    expect((by(all, 'Bob').damage, by(all, 'Bob').damageTaken, by(all, 'Bob').deaths), (0, 30, 1));
    final goblin = a.summaries(enemies: ['Goblin']);
    expect((by(goblin, 'Alice').damageTaken, by(goblin, 'Alice').defeats), (40, 1));
    expect(goblin.any((s) => s.name == 'Bob'), isFalse);
    final orc = a.summaries(enemies: ['Orc']);
    expect((by(orc, 'Bob').damageTaken, by(orc, 'Bob').deaths), (30, 1));
  });

  test('魅了された味方の攻撃は受けた側の被ダメージ・戦闘不能に数え、与ダメージ・撃破には数えない', () {
    final ev = feed([
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 1),
      ('Bobの攻撃→Goblinに、50ダメージ。', 0x19, 2),
      ('Aliceの攻撃→Bobに、30ダメージ。', 0x14, 3),
      ('Aliceは、Bobを倒した。', 0x14, 4),
    ]);
    final s = summarize(ev, Roster()..addAll(ev));
    final alice = s.firstWhere((x) => x.name == 'Alice');
    final bob = s.firstWhere((x) => x.name == 'Bob');
    expect((alice.damage, alice.defeats), (100, 0));
    expect((bob.damageTaken, bob.deaths), (30, 1));
  });

  test('「〜に倒された」の行も、倒された側の戦闘不能に数える', () {
    final ev = feed([
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 1),
      ('Bobの攻撃→Goblinに、50ダメージ。', 0x19, 2),
      ('Goblinの攻撃→Bobに、40ダメージ。', 0x20, 3),
      ('Bobは、Goblinに倒された…。', 0x24, 4),
      ('Aliceは、Bobに倒された…。', 0x24, 5),
    ]);
    final s = summarize(ev, Roster()..addAll(ev));
    final alice = s.firstWhere((x) => x.name == 'Alice');
    final bob = s.firstWhere((x) => x.name == 'Bob');
    expect((alice.deaths, alice.defeats), (1, 0));
    expect((bob.deaths, bob.defeats), (1, 0));
  });

  test('敵で絞り込む', () {
    final ev = feed([
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 1),
      ('Aliceの攻撃→Orcに、70ダメージ。', 0x14, 2),
      ('Bobの攻撃→Goblinに、50ダメージ。', 0x19, 3),
      ('Orcの攻撃→Bobに、30ダメージ。', 0x20, 4),
    ]);
    final r = Roster()..addAll(ev);
    expect(ev.map(r.enemyOf), ['Goblin', 'Orc', 'Goblin', 'Orc']);
    expect(enemiesByRecent(ev, r), [(name: 'Orc', damage: 70), (name: 'Goblin', damage: 150)]);
    final s = summarize(ev.where((e) => r.enemyOf(e) == 'Goblin'), r);
    expect({for (final x in s) x.name: x.damage}, {'Alice': 100, 'Bob': 50});
  });

  test('複数の敵と複数の味方で絞り込む。戦闘時間は同時に戦った分を重ねない', () {
    final ev = feed([
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 1),
      ('Aliceの攻撃→Orcに、70ダメージ。', 0x14, 2),
      ('Bobの攻撃→Goblinに、50ダメージ。', 0x19, 3),
      ('Bobの攻撃→Koboldに、20ダメージ。', 0x19, 4),
      ('Carolの攻撃→Orcに、10ダメージ。', 0x19, 5),
      ('Aliceの攻撃。クリティカル！', 0x14, 6),
      ('→Koboldに、999ダメージ。', 0x14, 6),
    ]);
    final t0 = DateTime(2026, 11, 19, 12);
    // Goblin と Orc は 0〜4 秒に入り混じって戦い、Kobold は 60 秒後に別の戦闘。
    for (final (i, sec) in [(0, 0), (1, 2), (2, 4), (3, 60), (4, 3)]) {
      ev[i].observedAt = t0.add(Duration(seconds: sec));
    }
    final a = SummaryAccumulator()..add(ev, Roster()..addAll(ev));
    final s = a.summaries(enemies: ['Goblin', 'Orc']);
    expect({for (final x in s) x.name: x.damage}, {'Alice': 170, 'Bob': 50, 'Carol': 10});
    expect(a.timeOf(enemies: ['Goblin', 'Orc']), const Duration(seconds: 5));
    expect(a.timeOf(enemies: ['Goblin']), const Duration(seconds: 5));
    expect(a.timeOf(enemies: ['Goblin', 'Kobold']), const Duration(seconds: 6));
    expect(s.first.dps, 170 / 5);
    expect(a.summaries(enemies: ['Goblin', 'Orc'], names: ['Bob', 'Carol']).map((x) => x.name), [
      'Bob',
      'Carol',
    ]);
    expect(a.summaries(enemies: ['Nobody']), isEmpty);
    expect(a.summaries(names: ['Alice']).single.damage, a.summaries().first.damage);
  });

  test('魔法とマジックバーストを分けて数える', () {
    final ev = feed([
      ('Bobの攻撃→Goblinに、50ダメージ。', 0x19, 1),
      ('BobのBarが発動。', 0x19, 2),
      ('→Goblinに、300ダメージ。', 0x19, 2),
      ('BobのBarが発動。', 0x19, 3),
      ('→マジックバースト！Goblinに、800ダメージ。', 0x19, 3),
      ('BobのBarが発動。', 0x19, 4),
      ('→マジックバースト！Goblinに、900ダメージ。', 0x19, 4),
    ]);
    final b = summarize(ev, Roster()..addAll(ev)).single;
    expect(b.spellDamage, 300);
    expect((b.spellCasts, b.normalSpellCasts), (3, 1));
    expect(b.mbCount, 2);
    expect(b.mbDamage, 1700);
    expect(b.mbMax, 900);
    expect(b.mbMin, 800);
    expect(b.mbAverage, 850);
    expect(b.damage, 50 + 300 + 1700);
  });

  test('魔法の回数と魔法別の集計。範囲魔法は 1 回と数え、外れた回数と MB を含む', () {
    final ev = feed([
      ('Bobの攻撃→Goblinに、50ダメージ。', 0x19, 1),
      ('BobのFooが発動。', 0x19, 2),
      ('→Goblinに、300ダメージ。', 0x19, 2),
      ('BobのFooが発動。', 0x19, 3),
      ('→マジックバースト！Goblinに、800ダメージ。', 0x19, 3),
      ('BobのFooが発動。', 0x19, 4),
      ('→Goblinに、ミス。', 0x19, 4),
      ('BobのBarが発動。', 0x19, 5),
      ('→Goblinに、200ダメージ。', 0x19, 5),
      ('→Orcに、150ダメージ。', 0x19, 6),
      ('BobのケアルがBobに発動。', 0x19, 7),
      ('→BobのHPが、100回復。', 0x18, 7),
    ]);
    final a = SummaryAccumulator()..add(ev, Roster()..addAll(ev));
    final b = a.summaries().single;
    expect(b.spellCasts, 4); // Foo 3 回（外れ・MB を含む）+ 範囲の Bar 1 回。回復は数えない
    // 通常の魔法: MB の詠唱を除く 3 回（外れ・範囲 1 回を含む）。最大・最小は 1 対象あたり
    expect((b.normalSpellCasts, b.spellMax, b.spellMin), (3, 300, 150));
    expect(b.spellAverage, closeTo(650 / 3, 1e-9));
    final foo = b.spellsByName['Foo']!;
    expect((foo.casts, foo.mbCount, foo.damage, foo.max), (3, 1, 1100, 800));
    expect(foo.average, closeTo(1100 / 3, 1e-9));
    // 通常と MB に分けた魔法別の集計（外れは通常の回数に入る）
    expect((foo.normalCasts, foo.normalDamage, foo.normalMax), (2, 300, 300));
    expect(foo.normalAverage, 150);
    expect((foo.mbCount, foo.mbDamage, foo.mbMax, foo.mbAverage), (1, 800, 800, 800));
    final bar = b.spellsByName['Bar']!;
    expect((bar.casts, bar.mbCount, bar.damage, bar.max), (1, 0, 350, 200));
    expect((bar.normalCasts, bar.normalDamage, bar.normalMax, bar.mbAverage), (1, 350, 200, null));
    expect(b.spellsByName.keys, unorderedEquals(['Foo', 'Bar']));
    final row = summaryToTsv([b]).trimRight().split('\n')[1].split('\t');
    expect(row[summaryColumns.indexOf('魔法回数')], '4');
    // 敵で絞ると、その敵に唱えた分だけ数える（範囲の 2 体目だけの敵には回数が付かない）
    expect(a.summaries(enemies: ['Goblin']).single.spellCasts, 4);
    expect(a.summaries(enemies: ['Orc']).single.spellCasts, 0);
    final gob = a.summaries(enemies: ['Goblin']).single;
    expect((gob.normalSpellCasts, gob.spellMax, gob.spellMin), (3, 300, 200));
    final orc = a.summaries(enemies: ['Orc']).single;
    expect((orc.normalSpellCasts, orc.spellMax, orc.spellMin), (0, 150, 150));
    expect(a.summaries(enemies: ['Orc']).single.spellsByName['Bar']!.damage, 150);
    final gobFoo = a.summaries(enemies: ['Goblin']).single.spellsByName['Foo']!;
    expect(
      (gobFoo.normalCasts, gobFoo.normalDamage, gobFoo.mbDamage, gobFoo.mbMax),
      (2, 300, 800, 800),
    );
  });

  test('DPS は時刻の分かる事実だけで、長い空白を除いた戦闘時間で割る', () {
    final ev = feed([
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 1),
      ('Aliceの攻撃→Goblinに、300ダメージ。', 0x14, 2),
      ('Aliceの攻撃→Goblinに、200ダメージ。', 0x14, 3),
      ('Aliceの攻撃→Orcに、400ダメージ。', 0x14, 4),
    ]);
    final t0 = DateTime(2026, 11, 19, 12);
    ev[1].observedAt = t0;
    ev[2].observedAt = t0.add(const Duration(seconds: 4));
    ev[3].observedAt = t0.add(const Duration(seconds: 64)); // 60 秒の空白は数えない
    final r = Roster()..addAll(ev);
    expect(combatTime(ev, r), const Duration(seconds: 6));
    final a = summarize(ev, r).single;
    expect(a.damage, 1000);
    expect(a.timedDamage, 900);
    expect(a.dps, 150);
    expect(summarize(ev.take(1), r).single.dps, isNull);
  });

  test('倒していない敵との空白は、長くても戦闘時間に入れる', () {
    final ev = feed([
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 1),
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 2),
      ('Aliceの攻撃→Orcに、100ダメージ。', 0x14, 3),
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 4),
      ('Aliceは、Goblinを倒した。', 0x24, 5),
      ('技連携・光→Goblinに、500ダメージ。', 0x14, 6),
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 7),
      ('Aliceの攻撃→Orcに、100ダメージ。', 0x14, 8),
    ]);
    expect(ev.map((e) => e.stat), [
      'melee',
      'melee',
      'melee',
      'melee',
      'defeat',
      'sc',
      'melee',
      'melee',
    ]);
    final t0 = DateTime(2026, 11, 19, 12);
    // Goblin は 0・15・45 秒に戦って 45 秒に倒す。倒した行と同じ時刻の技連携は続きにしない。
    // 75 秒の Goblin は同名の別の敵。Orc は 30 秒と 200 秒で、間が上限（2 分）を超える。
    for (final (i, sec) in [0, 15, 30, 45, 45, 45, 75, 200].indexed) {
      ev[i].observedAt = t0.add(Duration(seconds: sec));
    }
    final r = Roster()..addAll(ev);
    final a = SummaryAccumulator()..add(ev, r);
    expect(a.timeOf(), const Duration(seconds: 46 + 1 + 1));
    expect(a.timeOf(enemies: ['Goblin']), const Duration(seconds: 46 + 1));
    expect(a.timeOf(enemies: ['Orc']), const Duration(seconds: 2));
    expect(combatTime(ev, r), a.timeOf());
    // 上限を広げると、倒していない Orc との 30〜200 秒がひと続きになる。
    final wide = SummaryAccumulator(maxOpenGap: const Duration(minutes: 5))..add(ev, r);
    expect(wide.timeOf(), const Duration(seconds: 201));
    expect(wide.timeOf(enemies: ['Orc']), const Duration(seconds: 171));
  });

  test('ジョブ表記と連番で置き換え、敵の名前は残す', () {
    final m = NameMasker(jobs: {'Bob': '暗/侍'})
      ..learnNames(events.expand((e) => [e.actor, e.target]), roster);
    expect(m.display('Alice'), 'PC #1');
    expect(m.display('Bob'), '暗/侍 #1');
    expect(m.display('Carol'), 'PC #2');
    expect(m.display('Goblin'), 'Goblin');
  });

  test('本文の置き換えは英字の途中を変えない', () {
    final m = NameMasker()..learnNames(['Al'], roster);
    expect(m.maskText('Alの攻撃→Alexに'), 'PC #1の攻撃→Alexに');
  });

  test('ActorSummary.total は数・ダメージを足し、最大・最小を取り、率と平均を求め直す', () {
    final a = ActorSummary('Alice')
      ..damage = 1000
      ..damageTaken = 50
      ..defeats = 1
      ..meleeHits = 3
      ..meleeMisses = 1
      ..meleeCrits = 1
      ..meleeDamage = 300
      ..meleeMax = 150
      ..rangedHits = 1
      ..rangedDamage = 80
      ..rangedMax = 80
      ..wsCount = 1
      ..wsDamage = 500
      ..wsMax = 500
      ..wsMin = 500
      ..spellCasts = 2
      ..normalSpellCasts = 1
      ..spellDamage = 100
      ..spellMax = 100
      ..spellMin = 100
      ..mbCount = 1
      ..mbDamage = 20
      ..mbMax = 20
      ..mbMin = 20
      ..timedDamage = 1000
      ..dps = 10;
    a.wsByName['Foo'] = WsSummary('Foo')
      ..count = 1
      ..damage = 500
      ..max = 500;
    a.spellsByName['Fire'] = SpellSummary('Fire')
      ..casts = 2
      ..normalCasts = 1
      ..damage = 120
      ..max = 100
      ..normalDamage = 100
      ..normalMax = 100
      ..mbCount = 1
      ..mbDamage = 20
      ..mbMax = 20;
    final b = ActorSummary('Bob')
      ..damage = 600
      ..deaths = 1
      ..heal = 300
      ..meleeHits = 1
      ..meleeMisses = 3
      ..meleeDamage = 200
      ..meleeMax = 200
      ..rangedMisses = 1
      ..wsCount = 2
      ..wsMisses = 1
      ..wsDamage = 400
      ..wsMax = 300
      ..wsMin = 100
      ..spellCasts = 1
      ..normalSpellCasts = 1
      ..spellDamage = 300
      ..spellMax = 300
      ..spellMin = 300
      ..timedDamage = 600
      ..dps = 6;
    b.wsByName['Foo'] = WsSummary('Foo')
      ..count = 1
      ..misses = 1
      ..damage = 100
      ..max = 100;
    b.wsByName['Bar'] = WsSummary('Bar')
      ..count = 1
      ..damage = 300
      ..max = 300;
    b.spellsByName['Fire'] = SpellSummary('Fire')
      ..casts = 1
      ..normalCasts = 1
      ..damage = 300
      ..max = 300
      ..normalDamage = 300
      ..normalMax = 300;

    final t = ActorSummary.total('合計', [a, b]);
    expect(t.name, '合計');
    expect(t.damage, 1600);
    expect(t.damageTaken, 50);
    expect(t.defeats, 1);
    expect(t.deaths, 1);
    expect(t.heal, 300);
    expect(t.timedDamage, 1600);
    expect(t.dps, 16);
    // 通常攻撃・遠隔
    expect(t.meleeHits, 4);
    expect(t.meleeMax, 200);
    expect(t.accuracy, closeTo(4 / 8, 1e-9));
    expect(t.critRate, closeTo(1 / 4, 1e-9));
    expect(t.meleeAverage, closeTo(500 / 4, 1e-9));
    expect(t.rangedAccuracy, closeTo(1 / 2, 1e-9));
    expect(t.rangedMax, 80);
    // WS
    expect(t.wsAttempts, 4);
    expect(t.wsAccuracy, closeTo(3 / 4, 1e-9));
    expect(t.wsAverage, closeTo(900 / 3, 1e-9));
    expect(t.wsMax, 500);
    expect(t.wsMin, 100);
    expect(t.wsByName.keys, unorderedEquals(['Foo', 'Bar']));
    expect(t.wsByName['Foo']!.count, 2);
    expect(t.wsByName['Foo']!.damage, 600);
    expect(t.wsByName['Foo']!.max, 500);
    expect(t.wsByName['Foo']!.accuracy, closeTo(2 / 3, 1e-9));
    // 魔法・MB
    expect(t.spellCasts, 3);
    expect(t.normalSpellCasts, 2);
    expect(t.spellAverage, closeTo(400 / 2, 1e-9));
    expect(t.spellMax, 300);
    expect(t.spellMin, 100);
    expect(t.mbMin, 20);
    expect(t.mbAverage, 20);
    final fire = t.spellsByName['Fire']!;
    expect(fire.casts, 3);
    expect(fire.damage, 420);
    expect(fire.max, 300);
    expect(fire.normalAverage, closeTo(400 / 2, 1e-9));
    expect(fire.mbMax, 20);
    // 元の集計は変えない
    expect(a.wsByName['Foo']!.count, 1);
    expect(b.damage, 600);
  });

  test('ActorSummary.total の dps は全員が null なら null、空なら 0 件の集計', () {
    final t = ActorSummary.total('合計', [ActorSummary('A'), ActorSummary('B')]);
    expect(t.dps, isNull);
    expect(t.wsMin, isNull);
    expect(t.accuracy, isNull);
    final e = ActorSummary.total('合計', const []);
    expect(e.damage, 0);
    expect(e.dps, isNull);
    final one = ActorSummary.total('合計', [ActorSummary('A')..dps = 5, ActorSummary('B')]);
    expect(one.dps, 5);
  });

  test('ActorSummary.total は summaries の結果を足し合わせられる', () {
    final s = summarize(events, roster);
    final t = ActorSummary.total('合計', s);
    expect(t.damage, s.fold<int>(0, (a, x) => a + x.damage));
    expect(t.heal, 300);
    expect(t.meleeHits, 3);
  });

  test('集計表をタブ区切りにする', () {
    final tsv = summaryToTsv(summarize(events, roster), display: (n) => n == 'Alice' ? 'PC #1' : n);
    final rows = tsv.trimRight().split('\n').map((r) => r.split('\t')).toList();
    expect(rows.first, summaryColumns);
    expect(rows.length, 4);
    expect(rows[1].length, summaryColumns.length);
    expect(rows[1].take(3), ['PC #1', '1830', '97.3%']);
    expect(rows[1][3], ''); // 時刻がないので DPS は空欄
    expect(rows[1][5], '66.7%');
    expect(rows[1][summaryColumns.indexOf('WS 命中率')], '100.0%'); // WS は 1 回で、外れなし
    expect(rows[3][summaryColumns.indexOf('WS 命中率')], ''); // WS を撃っていない人は空欄
    expect(tsv, isNot(contains('Alice')));
  });
}
