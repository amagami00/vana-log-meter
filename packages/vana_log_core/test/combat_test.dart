import 'package:test/test.dart';
import 'package:vana_log_core/vana_log_core.dart';

import 'helpers.dart';

/// 行を順に流し込み、出てきた事実をまとめて返す。
List<CombatEvent> run(CombatParser p, List<(String, int, int)> lines) {
  var n = 0;
  return [
    for (final (text, mode, msg) in lines) ...p.add(logLine(text, mode: mode, msg: msg, line: ++n)),
  ];
}

void main() {
  test('通常攻撃の命中とミス', () {
    final e = run(CombatParser(), [
      ('Aliceの攻撃→Goblinに、120ダメージ。', 0x14, 1),
      ('Aliceの攻撃→Goblinに、ミス。', 0x14, 2),
    ]);
    expect(e.map((x) => x.stat), ['melee', 'miss']);
    expect(e.first.actor, 'Alice');
    expect(e.first.target, 'Goblin');
    expect(e.first.damage, 120);
    expect(e.first.isHit, isTrue);
    expect(e.last.isMiss, isTrue);
  });

  test('クリティカルは見出し行と矢印行を同じメッセージ番号でつなぐ', () {
    final p = CombatParser();
    final e = run(p, [('Aliceの攻撃。クリティカル！', 0x14, 5), ('→Goblinに、300ダメージ。', 0x14, 5)]);
    expect(e, hasLength(1));
    expect(e.single.stat, 'crit');
    expect(e.single.isCrit, isTrue);
    expect(e.single.actor, 'Alice');
    expect(e.single.damage, 300);
    expect(p.counts[LineCategory.context], 1);
  });

  test('構えの後の実行はウェポンスキル、追加ダメージと技連携は行為者を推定する', () {
    final e = run(CombatParser(), [
      ('Aliceは、Fooの構え。', 0x14, 1),
      ('Aliceは、Fooを実行。', 0x14, 2),
      ('→Goblinに、5000ダメージ。', 0x14, 2),
      ('技連携・光→Goblinに、7000ダメージ。', 0x14, 3),
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 4),
      ('追加ダメージ→Goblinに、30ダメージ。', 0x14, 5),
    ]);
    expect(e.map((x) => x.stat), ['ws', 'sc', 'melee', 'add']);
    expect(e[0].actionName, 'Foo');
    expect(e[0].damage, 5000);
    expect(e[1].scType, '光');
    expect(e[1].actor, 'Alice');
    expect(e[1].actorInferred, isTrue);
    expect(e[3].actor, 'Alice');
    expect(e[3].actorInferred, isTrue);
  });

  test('魔法の発動とマジックバースト', () {
    final e = run(CombatParser(), [
      ('Bobは、GoblinにBarを唱えた。', 0x19, 1),
      ('BobのBarが発動。', 0x19, 2),
      ('→マジックバースト！Goblinに、800ダメージ。', 0x19, 2),
    ]);
    expect(e.single.stat, 'mb');
    expect(e.single.actor, 'Bob');
    expect(e.single.actionName, 'Bar');
    expect(e.single.damage, 800);
  });

  test('範囲魔法の 2 体目以降は、メッセージ番号が増えても直前の行の文脈につなぐ', () {
    final p = CombatParser();
    final e = run(p, [
      ('AliceのBazが発動。', 0x14, 10),
      ('→Goblinに、600ダメージ。', 0x14, 10),
      ('→Orcに、610ダメージ。', 0x14, 11),
      ('→Koboldに、620ダメージ。', 0x14, 12),
      // 間に別の行が入ると、つながない。
      ('Bobの攻撃→Goblinに、ミス。', 0x19, 13),
      ('→Orcに、630ダメージ。', 0x14, 14),
      // モードが違えば、つながない。
      ('AliceのBazが発動。', 0x14, 15),
      ('→Goblinに、600ダメージ。', 0x14, 15),
      ('→Orcに、640ダメージ。', 0x1c, 16),
    ]);
    final hits = e.where((x) => (x.damage ?? 0) > 0);
    expect(hits.map((x) => (x.actor, x.target, x.damage)), [
      ('Alice', 'Goblin', 600),
      ('Alice', 'Orc', 610),
      ('Alice', 'Kobold', 620),
      ('Alice', 'Goblin', 600),
    ]);
    expect(hits.first.actionName, 'Baz');
    expect(p.counts[LineCategory.unparsed], 2);
  });

  test('敵の範囲攻撃は、対象ごとにモードやウィンドウが変わってもつなぐ', () {
    final p = CombatParser();
    // 対象が自分・パーティ・同盟で、モードが変わる。1+2 ではウィンドウもまたぐ。
    final e = [
      ...p.add(logLine('GoblinのBazが発動。', mode: 0xb9, msg: 20, line: 100)),
      ...p.add(logLine('→Aliceに、10ダメージ。', mode: 0xb9, msg: 20, line: 101)),
      ...p.add(logLine('→Bobに、11ダメージ。', mode: 0x20, msg: 21, window: 2, line: 50)),
      ...p.add(logLine('→Carolに、12ダメージ。', mode: 0x28, msg: 22, window: 2, line: 51)),
    ];
    expect(e.map((x) => (x.actor, x.target, x.damage, x.actionName)), [
      ('Goblin', 'Alice', 10, 'Baz'),
      ('Goblin', 'Bob', 11, 'Baz'),
      ('Goblin', 'Carol', 12, 'Baz'),
    ]);
    expect(p.counts[LineCategory.unparsed], 0);
  });

  test('味方の技の後の、向きの違う矢印の行はつながない（見出しの欠けた敵の範囲攻撃）', () {
    final p = CombatParser();
    final e = run(p, [
      ('Aliceは、Fooを実行。', 0xa3, 30),
      ('→Goblinに、500ダメージ。', 0xa3, 30),
      ('→Bobに、40ダメージ。', 0xb9, 31),
    ]);
    expect(e.map((x) => (x.actor, x.target)), [('Alice', 'Goblin')]);
    expect(p.counts[LineCategory.unparsed], 1);
  });

  test('見出しの行がない技のダメージ（クイックドローなど）', () {
    final e = run(CombatParser(), [('AliceのFooショット→Goblinに、900ダメージ。', 0x19, 1)]);
    expect(e.map((x) => (x.actor, x.target, x.damage, x.stat, x.actionName)), [
      ('Alice', 'Goblin', 900, 'ja', 'Fooショット'),
    ]);
  });

  test('反撃・回復・撃破', () {
    final e = run(CombatParser(), [
      ('Aliceの反撃効果→Goblinに、40ダメージ。', 0x14, 1),
      ('BobのBaz→AliceのHPが、250回復。', 0x19, 2),
      ('Aliceは、Goblinを倒した。', 0x14, 3),
    ]);
    expect(e.map((x) => x.stat), ['counter', 'heal', 'defeat']);
    expect(e[1].heal, 250);
    expect(e[1].target, 'Alice');
  });

  test('倒された側から書いた撃破は、行動者を倒した側にそろえる', () {
    final e = run(CombatParser(), [
      ('Aliceは、Goblinに倒された…。', 0x24, 1),
      ('Bobは、Aliceに倒された。', 0x24, 2),
    ]);
    expect(e.map((x) => (x.actor, x.target, x.stat)), [
      ('Goblin', 'Alice', 'defeat'),
      ('Alice', 'Bob', 'defeat'),
    ]);
  });

  test('戦闘以外の行・効果切れ・チャットは事実にしない', () {
    final p = CombatParser();
    final e = run(p, [
      ('装備セット1を実行しました。', 0x14, 1),
      ('Aliceは、Fooの効果がきれた。', 0x14, 2),
      ('[12:34] hello', 0x05, 3),
    ]);
    expect(e, isEmpty);
    expect(p.counts[LineCategory.unparsed], 0);
  });

  test('Roster は味方と敵を推定し、side を決める', () {
    final ev = run(CombatParser(), [
      ('Aliceの攻撃→Goblinに、10ダメージ。', 0x14, 1),
      ('Goblinの攻撃→Aliceに、5ダメージ。', 0x20, 2),
    ]);
    final r = Roster()..addAll(ev);
    expect(r.isAlly('Alice'), isTrue);
    expect(r.isEnemy('Goblin'), isTrue);
    expect(ev.map(r.sideOf), ['offense', 'defense']);
  });

  test('Roster は、魔法だけで戦う自分と、自分が受けた攻撃の行動者を判定する', () {
    final ev = run(CombatParser(), [
      ('AliceのBazが発動。', 0x14, 1),
      ('→Goblinに、600ダメージ。', 0x14, 1),
      ('Orcの攻撃→Aliceに、9ダメージ。', 0x1c, 2),
      ('Orcの攻撃→Aliceに、ミス。', 0x1d, 3),
    ]);
    final r = Roster()..addAll(ev);
    expect(r.isAlly('Alice'), isTrue);
    expect(r.self, {'Alice'});
    expect(r.isEnemy('Goblin'), isTrue);
    expect(r.isEnemy('Orc'), isTrue);
    expect(ev.map(r.sideOf), ['offense', 'defense', 'defense']);
  });

  test('Roster は、パーティの外（同盟など）の味方も、魔法だけで戦う人も味方にする', () {
    final ev = run(CombatParser(), [
      ('Aliceの攻撃→Goblinに、10ダメージ。', 0x14, 1),
      ('Daveの攻撃→Goblinに、20ダメージ。', 0xa3, 2),
      ('EveのBazが発動。', 0xa3, 3),
      ('→マジックバースト！Orcに、900ダメージ。', 0xa3, 3),
    ]);
    final r = Roster()..addAll(ev);
    expect(r.isAlly('Dave'), isTrue);
    expect(r.isAlly('Eve'), isTrue);
    expect(r.isEnemy('Orc'), isTrue);
    expect(r.self, {'Alice'});
    expect(ev.map(r.sideOf), ['offense', 'offense', 'offense']);
  });

  test('Roster は、殴らず殴られもしないパーティメンバーの後衛も、魔法や WS で味方にする', () {
    final ev = run(CombatParser(), [
      ('Aliceの攻撃→Goblinに、10ダメージ。', 0x14, 1),
      ('Goblinの攻撃→Bobに、5ダメージ。', 0x20, 2),
      ('CarolのBazが発動。', 0x19, 3),
      ('→マジックバースト！Goblinに、1227ダメージ。', 0x19, 3),
      ('Daveは、Fooを実行。', 0x1a, 4),
      ('→Goblinに、300ダメージ。', 0x1a, 4),
    ]);
    final r = Roster()..addAll(ev);
    expect(r.allies, containsAll(['Alice', 'Bob', 'Carol', 'Dave']));
    expect(r.self, {'Alice'});
    expect(r.isEnemy('Goblin'), isTrue);
    expect(ev.map(r.sideOf), ['offense', 'defense', 'offense', 'offense']);

    final s = {for (final a in summarize(ev, r)) a.name: a.damage};
    expect(s['Carol'], 1227);
    expect(s['Dave'], 300);
  });

  test('Roster は、パーティメンバーの行動でも、敵と分かっている名前を味方にしない', () {
    final ev = run(CombatParser(), [
      ('Goblinの攻撃→Aliceに、5ダメージ。', 0x20, 1),
      ('Aliceの攻撃→Goblinに、10ダメージ。', 0x14, 2),
      // 範囲攻撃のつなぎ違いなどで、敵が行動者になった行。
      ('GoblinのBazが発動。', 0x19, 3),
      ('→Orcに、50ダメージ。', 0x19, 3),
    ]);
    final r = Roster()..addAll(ev);
    expect(r.isAlly('Goblin'), isFalse);
    expect(r.isEnemy('Goblin'), isTrue);
  });

  test('遠隔攻撃の命中とミス（「！」「！！」で終わる命中も読む）', () {
    final e = run(CombatParser(), [
      ('Aliceの遠隔攻撃→Goblinに、250ダメージ。', 0x14, 1),
      ('Aliceの遠隔攻撃→Goblinに、ミス。', 0x14, 2),
      ('Aliceの遠隔攻撃→Goblinに、300ダメージ！', 0x14, 3),
      ('Aliceの遠隔攻撃→Goblinに、400ダメージ！！', 0x14, 4),
    ]);
    expect(e.map((x) => (x.actionType, x.stat)), [
      ('ranged', 'ranged'),
      ('ranged', 'miss'),
      ('ranged', 'ranged'),
      ('ranged', 'ranged'),
    ]);
    expect(e.map((x) => x.damage), [250, null, 300, 400]);
    expect(e.any((x) => x.isCrit), isFalse);
    expect(Roster()..addAll(e), isA<Roster>().having((r) => r.isAlly('Alice'), 'ally', isTrue));
  });

  test('WS のミスは実行行の文脈につなぐ', () {
    final e = run(CombatParser(), [
      ('Aliceは、Fooの構え。', 0x14, 1),
      ('Aliceは、Fooを実行。', 0x14, 2),
      ('→Goblinに、ミス。', 0x14, 2),
    ]);
    expect(e.single.actionType, 'ws');
    expect(e.single.stat, 'miss');
    expect(e.single.actionName, 'Foo');
    expect(e.single.hitNo, 1);
  });

  test('同じ WS を続けて 2 回構えたら、2 回の実行をどちらも WS とする', () {
    final e = run(CombatParser(), [
      ('Aliceは、Fooの構え。', 0x14, 1),
      ('Aliceは、Fooの構え。', 0x14, 2),
      ('Aliceは、Fooを実行→Goblinに、ミス。', 0x72, 3),
      ('Aliceは、Fooを実行。', 0x14, 4),
      ('→Goblinに、500ダメージ。', 0x14, 4),
      ('Aliceは、Fooを実行。', 0x14, 5),
      ('→Goblinに、600ダメージ。', 0x14, 5),
    ]);
    expect(e.map((x) => (x.actionType, x.stat)), [('ws', 'miss'), ('ws', 'ws'), ('ja', 'ja')]);
  });

  test('見出しと最初の対象が 1 行の技・魔法は、その行と続く範囲の対象を読む', () {
    final p = CombatParser();
    final e = run(p, [
      ('Aliceは、Barを実行→Goblinに、ミス。', 0x72, 1),
      ('→Hobgoblinに、80ダメージ。', 0x14, 2),
      ('Bobの土門の計が発動→Goblinに、0ダメージ。', 0x14, 3),
    ]);
    expect(e.map((x) => (x.actor, x.actionType, x.stat, x.target)), [
      ('Alice', 'ja', 'miss', 'Goblin'),
      ('Alice', 'ja', 'ja', 'Hobgoblin'),
      ('Bob', 'spell', 'spell', 'Goblin'),
    ]);
    expect(p.counts[LineCategory.unparsed], 0);
  });

  test('レジストの前置きを除いて読み、「N HP 回復」の形も回復とする', () {
    final e = run(CombatParser(), [
      ('Aliceの土門の計が発動。', 0x14, 1),
      ('→レジスト効果発動！Goblinに、50ダメージ。', 0x14, 1),
      ('Aliceは、Bazを実行→Bobは、900HP回復。', 0x18, 2),
    ]);
    expect(e.map((x) => (x.stat, x.damage, x.heal)), [('spell', 50, null), ('heal', null, 900)]);
    expect(e.last.target, 'Bob');
  });

  test('カウンターは攻撃を受けた側の反撃、追加効果の HP 吸収は追加ダメージとする', () {
    final p = CombatParser();
    final e = run(p, [
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 1),
      ('追加効果→GoblinのHPを30吸収した。', 0x14, 2),
      ('追加効果→GoblinのMPを10吸収した。', 0x14, 3),
      ('Aliceのカウンター→Goblinは、70ダメージ。', 0x14, 5),
    ]);
    expect(e.map((x) => (x.actor, x.stat, x.damage)), [
      ('Alice', 'melee', 100),
      ('Alice', 'add', 30),
      ('Alice', 'counter', 70),
    ]);
    expect(e.last.target, 'Goblin');
  });

  test('攻撃を吸収した回復・報酬・コマンド不可の行は事実にも、読めない行にもしない', () {
    final p = CombatParser();
    final e = run(p, [
      ('Aliceの攻撃→GoblinのHPが、50回復！', 0x2B, 1),
      ('Aliceは、ポーションを手にいれた！', 0x7F, 2),
      ('Goblinに近づかないとコマンドが実行できない。', 0x7A, 3),
      ('『魔法ダメージで倒す』を受領しました。', 0x79, 6),
      ('Aliceは、Goblinにプロテスを唱えた。', 0x34, 4),
      ('Aliceは、プロテスを唱えた。', 0x34, 5),
    ]);
    expect(e, isEmpty);
    expect(p.counts[LineCategory.unparsed], 0);
  });
}
