import 'package:test/test.dart';
import 'package:vana_log_core/vana_log_core.dart';

import 'helpers.dart';

/// 監視中の流れ（読み込みごとに名簿→集計→CSV 行）を再現し、集計と CSV を返す。
/// 1 回目の読み込みは時刻なし、2 回目以降は [times] の時刻を付ける。
({SummaryAccumulator live, String csv}) record(
  List<List<(String, int, int)>> batches,
  List<DateTime?> times,
) {
  final p = CombatParser();
  final roster = Roster();
  final live = SummaryAccumulator();
  final startedAt = DateTime(2026, 11, 20, 12);
  final rows = <Map<String, Object?>>[];
  var n = 0;
  for (final (i, batch) in batches.indexed) {
    final added = [
      for (final (text, mode, msg) in batch)
        ...p.add(
          logLine(text, mode: mode, msg: msg, line: ++n),
          observedAt: times[i],
        ),
    ];
    roster.addAll(added);
    live.add(added, roster);
    rows.addAll(toRows(added, session: 's1', roster: roster, startedAt: startedAt));
  }
  return (live: live, csv: toCsv(rows));
}

List<String> describe(List<ActorSummary> list, [String Function(String)? display]) => [
  for (final s in list)
    [
      (display ?? (n) => n)(s.name),
      s.damage,
      s.meleeHits,
      s.meleeMisses,
      s.meleeCrits,
      s.wsCount,
      s.wsMax,
      s.wsMisses,
      s.meleeMax,
      s.rangedHits,
      s.rangedMisses,
      s.rangedDamage,
      [for (final w in s.wsByName.values) '${w.name}:${w.count}/${w.misses}/${w.damage}/${w.max}'],
      s.addDamage,
      s.scDamage,
      s.heal,
      s.damageTaken,
      s.defeats,
      s.deaths,
      s.dps?.toStringAsFixed(3),
    ].join('|'),
];

void main() {
  final t0 = DateTime(2026, 11, 20, 12, 0, 5, 250);
  final batches = [
    [
      ('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 1),
      // パーティメンバーの行動（0x19）なので、殴る前の WS でも Bob を味方と判定する。
      ('Bobは、Fooを実行。', 0x19, 2),
      ('→Goblinに、500ダメージ。', 0x19, 2),
    ],
    [
      ('Bobの攻撃→Goblinに、50ダメージ。', 0x19, 3),
      ('Aliceの攻撃→Goblinに、ミス。', 0x14, 4),
      ('CarolのBaz→AliceのHPが、300回復。', 0x19, 5),
    ],
    [
      ('Aliceの攻撃。クリティカル！', 0x14, 6),
      ('→Orcに、200ダメージ。', 0x14, 6),
      ('Orcの攻撃→Aliceに、40ダメージ。', 0x20, 7),
      ('Aliceは、Goblinを倒した。', 0x14, 8),
      ('Orcは、Bobを倒した。', 0x20, 9),
    ],
  ];
  final times = [null, t0, t0.add(const Duration(milliseconds: 3500))];

  test('書き出した CSV を読み戻すと、監視中と同じ集計になる', () {
    final rec = record(batches, times);
    final log = RecordedLog()..addCsv(rec.csv, source: 'a.csv');
    expect(describe(log.summary.summaries()), describe(rec.live.summaries()));
    expect(log.summary.enemies(), rec.live.enemies());
    expect(
      describe(log.summary.summaries(enemies: ['Goblin'])),
      describe(rec.live.summaries(enemies: ['Goblin'])),
    );
    expect(log.summary.timeOf(), rec.live.timeOf());
    expect(log.summary.timeOf(), const Duration(milliseconds: 4500));
    expect(log.eventCount, rec.live.count);
    // Bob の WS（500）と通常攻撃（50）の両方を数える。
    expect(log.summary.summaries().firstWhere((s) => s.name == 'Bob').damage, 550);
    final alice = log.summary.summaries().firstWhere((s) => s.name == 'Alice');
    expect((alice.damageTaken, alice.defeats, alice.deaths), (40, 1, 0));
    expect(log.summary.summaries().firstWhere((s) => s.name == 'Bob').deaths, 1);
    expect(log.sources, ['a.csv']);
  });

  test('名簿は読み込みごとに更新する（後から敵と分かった名前の、それ以前の回復も監視中と同じ）', () {
    final rec = record(
      [
        [('GoblinのBaz→GoblinのHPが、300回復。', 0x19, 1)],
        [('Aliceの攻撃→Goblinに、100ダメージ。', 0x14, 2)],
      ],
      [t0, t0.add(const Duration(seconds: 1))],
    );
    final log = RecordedLog()..addCsv(rec.csv, source: 'a.csv');
    expect(rec.live.summaries().firstWhere((s) => s.name == 'Goblin').heal, 300);
    expect(describe(log.summary.summaries()), describe(rec.live.summaries()));
  });

  test('戦闘の行は同じ行の事実を 1 行にまとめ、時刻なしの行は null', () {
    final log = RecordedLog()..addCsv(record(batches, times).csv, source: 'a.csv');
    expect(log.combatLines.map((l) => l.line.text), [
      'Aliceの攻撃→Goblinに、100ダメージ。',
      '→Goblinに、500ダメージ。',
      'Bobの攻撃→Goblinに、50ダメージ。',
      'Aliceの攻撃→Goblinに、ミス。',
      'CarolのBaz→AliceのHPが、300回復。',
      '→Orcに、200ダメージ。',
      'Orcの攻撃→Aliceに、40ダメージ。',
      'Aliceは、Goblinを倒した。',
      'Orcは、Bobを倒した。',
    ]);
    expect(log.combatLines.first.observedAt, isNull);
    // 時刻の間隔は elapsed（ミリ秒）で戻る。絶対時刻は time 列が秒単位のため 1 秒未満ずれうる。
    final first = log.combatLines.elementAt(2).observedAt!;
    final last = log.combatLines.last.observedAt!;
    expect(last.difference(first), const Duration(milliseconds: 3500));
    expect(t0.difference(first).inMilliseconds.abs(), lessThan(1000));
    expect(log.combatLines.first.line.mode, 0x14);
    expect(log.combatLines.first.line.lineNo, 1);
  });

  test('以前の版で名前を隠した CSV も同じ集計になり、表記はそのまま読む', () {
    final rec = record(batches, times);
    const labels = {'Alice': '戦/侍 #1', 'Bob': 'PC #1'};
    final masked = labels.entries.fold(rec.csv, (csv, e) => csv.replaceAll(e.key, e.value));
    final log = RecordedLog()..addCsv(masked, source: 'a.csv');
    expect(
      describe(log.summary.summaries()),
      describe(rec.live.summaries(), (n) => labels[n] ?? n),
    );
    expect(log.names, containsAll(['戦/侍 #1', 'PC #1', 'Goblin']));
    expect(log.names.where(isMaskedLabel), containsAll(['戦/侍 #1', 'PC #1']));
    expect(isMaskedLabel('Goblin'), isFalse);
  });

  test('引用符・カンマ・改行を含む本文と、BOM なし・LF 改行を読む', () {
    final rows = toRows([...CombatParser().add(logLine('Aliceの攻撃→Goblinに、1ダメージ。'))], session: 's2');
    final csv = toCsv([
      {...rows.single, 'text': 'a,"b"\r\nc'},
    ]);
    final log = RecordedLog()..addCsv(csv.substring(1).replaceAll('\r\n', '\n'), source: 'b.csv');
    expect(log.combatLines.single.line.text, 'a,"b"\nc');
    expect(log.summary.summaries().single.damage, 1);
  });

  test('複数のファイルを合算する', () {
    final csv = record(batches, times).csv;
    final log = RecordedLog()
      ..addCsv(csv, source: 'a.csv')
      ..addCsv(csv.replaceAll('s1,', 's2,'), source: 'b.csv');
    final one = RecordedLog()..addCsv(csv, source: 'a.csv');
    expect(log.eventCount, one.eventCount * 2);
    expect(log.summary.summaries().first.damage, one.summary.summaries().first.damage * 2);
  });

  test('このアプリの CSV でなければ読まず、集計も変えない', () {
    final log = RecordedLog();
    expect(
      () => log.addCsv('a,b\r\n1,2\r\n', source: 'x.csv'),
      throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('session'))),
    );
    final broken = record(batches, times).csv.replaceFirst(RegExp(r'\r\ns1,1,'), '\r\ns1,x,');
    expect(() => log.addCsv(broken, source: 'y.csv'), throwsFormatException);
    expect(() => log.addCsv('', source: 'z.csv'), throwsFormatException);
    expect(() => log.addCsv('${csvHeader()}"abc', source: 'q.csv'), throwsFormatException);
    expect(log.eventCount, 0);
    expect(log.sources, isEmpty);
  });

  group('生ログの TSV', () {
    /// 監視中の流れを再現し、集計と生ログの TSV を返す。時刻は秒単位（TSV の精度）にそろえる。
    ({SummaryAccumulator live, String tsv}) recordRaw(
      List<List<(String, int, int)>> batches,
      List<DateTime?> times,
    ) {
      final p = CombatParser();
      final roster = Roster();
      final live = SummaryAccumulator();
      final sb = StringBuffer(rawLogHeader());
      var n = 0;
      for (final (i, batch) in batches.indexed) {
        final added = <CombatEvent>[];
        final lines = <({LogLine line, DateTime? observedAt})>[];
        for (final (text, mode, msg) in batch) {
          final line = logLine(text, mode: mode, msg: msg, line: ++n);
          added.addAll(p.add(line, observedAt: times[i]));
          if (p.lastCategory != LineCategory.other) lines.add((line: line, observedAt: times[i]));
        }
        roster.addAll(added);
        live.add(added, roster);
        sb.write(rawLogRows(lines));
      }
      return (live: live, tsv: sb.toString());
    }

    final s0 = DateTime(2026, 11, 20, 12, 0, 5);
    final secTimes = [null, s0, s0.add(const Duration(seconds: 3))];

    test('解釈し直して、監視中と同じ集計になる', () {
      final rec = recordRaw(batches, secTimes);
      final log = RecordedLog()..addRawTsv(rec.tsv, source: 'a-raw.tsv');
      expect(describe(log.summary.summaries()), describe(rec.live.summaries()));
      expect(log.summary.enemies(), rec.live.enemies());
      expect(log.summary.timeOf(), rec.live.timeOf());
      expect(log.eventCount, rec.live.count);
      expect(log.names, containsAll(['Alice', 'Bob', 'Goblin', 'Orc']));
      expect(log.combatLines.length, 11);
      expect(log.combatLines.first.observedAt, isNull);
      expect(log.combatLines.last.observedAt, s0.add(const Duration(seconds: 3)));
      expect(log.combatLines.first.line.lineNo, 1);
      expect(log.sources, ['a-raw.tsv']);
    });

    test('time はミリ秒まで書き、読み戻すと戦闘時間も監視中と同じ', () {
      final rec = recordRaw(batches, times);
      expect(rec.tsv, contains('2026-11-20 12:00:05.250\t'));
      final log = RecordedLog()..addRawTsv(rec.tsv, source: 'a-raw.tsv');
      expect(describe(log.summary.summaries()), describe(rec.live.summaries()));
      expect(log.summary.timeOf(), const Duration(milliseconds: 4500));
      expect(log.combatLines.last.observedAt, times.last);
    });

    test('生ログから作り直した CSV は、監視中に同時に書いた CSV と同じ', () {
      final live = record(batches, times).csv;
      final rec = recordRaw(batches, times);
      final csv = rawTsvToCsv(rec.tsv, session: 's1', startedAt: DateTime(2026, 11, 20, 12));
      expect(csv, live);
      // 作った CSV は「記録を開く」でそのまま読める。
      final log = RecordedLog()..addCsv(csv, source: 'a-events.csv');
      expect(describe(log.summary.summaries()), describe(rec.live.summaries()));
    });

    test('起点を省くと、最初に時刻の付いた行を elapsed の 0 秒にする', () {
      final csv = rawTsvToCsv(recordRaw(batches, times).tsv, session: 'x');
      final rows = csv.split('\r\n').skip(1).where((r) => r.isNotEmpty).toList();
      expect(rows.first.split(',')[5], isEmpty);
      expect(rows.where((r) => r.split(',')[5] == '0.000'), isNotEmpty);
      expect(rows.last.split(',')[5], '3.500');
    });

    test('このアプリの TSV でなければ CSV を作らない', () {
      expect(() => rawTsvToCsv('a\tb\r\n', session: 'x'), throwsFormatException);
    });

    test('ファイル名から session・起点・CSV の名前を決める', () {
      final named = eventsCsvNameFor('vanalog-20261120-120000-raw.tsv');
      expect(named.session, '20261120-120000');
      expect(named.startedAt, DateTime(2026, 11, 20, 12));
      expect(named.csvName, 'vanalog-20261120-120000-events.csv');
      final other = eventsCsvNameFor('mylog.tsv');
      expect(other.session, 'mylog');
      expect(other.startedAt, isNull);
      expect(other.csvName, 'mylog-events.csv');
    });

    test('time が秒単位の古い TSV も読む', () {
      final rec = recordRaw(batches, secTimes);
      final old = rec.tsv.replaceAll(RegExp(r'\.\d{3}\t'), '\t');
      expect(old, isNot(contains('.000\t')));
      final log = RecordedLog()..addRawTsv(old, source: 'old-raw.tsv');
      expect(describe(log.summary.summaries()), describe(rec.live.summaries()));
    });

    test('引用符を含む本文と、BOM なし・LF 改行を読む', () {
      final tsv =
          rawLogHeader().substring(1).replaceAll('\r\n', '\n') +
          rawLogRows([(line: logLine('"Alice"の攻撃→Goblinに、7ダメージ。'), observedAt: s0)])
              .replaceAll('\r\n', '\n');
      final log = RecordedLog()..addRawTsv(tsv, source: 'b-raw.tsv');
      expect(log.combatLines.single.line.text, '"Alice"の攻撃→Goblinに、7ダメージ。');
      expect(log.eventCount, 1);
    });

    test('このアプリの TSV でなければ読まず、集計も変えない', () {
      final log = RecordedLog();
      expect(
        () => log.addRawTsv('a\tb\r\n1\t2\r\n', source: 'x.tsv'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('log_window'))),
      );
      expect(() => log.addRawTsv('', source: 'z.tsv'), throwsFormatException);
      final good = recordRaw(batches, secTimes).tsv;
      final rows = good.split('\r\n');
      final cells = rows[3].split('\t');
      cells[5] = 'zz'; // f1
      rows[3] = cells.join('\t');
      expect(
        () => log.addRawTsv(rows.join('\r\n'), source: 'y.tsv'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('4 行目'))),
      );
      // 事実の CSV は生ログとしては読まない。
      expect(
        () => log.addRawTsv(record(batches, times).csv, source: 'c.csv'),
        throwsFormatException,
      );
      expect(log.eventCount, 0);
      expect(log.combatLines, isEmpty);
      expect(log.sources, isEmpty);
    });
  });
}
