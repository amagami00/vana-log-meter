import 'package:vana_log_core/vana_log_core.dart';

import 'actor_detail.dart';

/// 集計表の 1 列。画面の表と画像の表で共通に使う。[cell] は表に出す文字列。
typedef SummaryColumn = ({
  String title,
  String? tooltip,
  String Function(ActorSummary s, SummaryCellContext c) cell,
});

/// 列の値を作るときに使う、表全体の情報。
typedef SummaryCellContext = ({int total, String Function(String) display});

/// 集計表の列。見出しと並びは [summaryColumns]（TSV の見出し）と同じにする。
final List<SummaryColumn> summaryTableColumns = [
  (title: '名前', tooltip: '行を押すと、その人の詳細を右に出す', cell: (s, c) => c.display(s.name)),
  (title: '与ダメージ', tooltip: null, cell: (s, c) => formatInt(s.damage)),
  (title: '割合', tooltip: null, cell: (s, c) => c.total == 0 ? '–' : formatPct(s.damage / c.total)),
  (
    title: 'DPS',
    tooltip: '戦闘時間 1 秒あたりの与ダメージ。開始後に読んだ行だけで計算し、10 秒を超える空白は戦闘時間に入れない（倒していない敵との空白は 2 分まで入れる）',
    cell: (s, c) => s.dps == null ? '–' : s.dps!.toStringAsFixed(1),
  ),
  (title: '通常攻撃', tooltip: null, cell: (s, c) => formatInt(s.meleeDamage)),
  (title: '命中率', tooltip: null, cell: (s, c) => formatPct(s.accuracy)),
  (title: 'クリ率', tooltip: null, cell: (s, c) => formatPct(s.critRate)),
  (title: 'WS 回数', tooltip: '実行した WS の総数（外れた回数を含む）', cell: (s, c) => formatInt(s.wsAttempts)),
  (title: 'WS 命中率', tooltip: 'WS が最初の対象に当たった割合', cell: (s, c) => formatPct(s.wsAccuracy)),
  (
    title: 'WS 平均',
    tooltip: '命中した WS の平均ダメージ（外れた回数は含めない）',
    cell: (s, c) => s.wsAverage == null ? '–' : formatInt(s.wsAverage!.round()),
  ),
  (title: 'WS 最大', tooltip: null, cell: (s, c) => formatInt(s.wsMax)),
  (title: '魔法', tooltip: null, cell: (s, c) => formatInt(s.spellDamage)),
  (
    title: '魔法回数',
    tooltip: 'ダメージを与える魔法を唱えた回数（範囲魔法は 1 回、外れた回数と MB を含む。弱体・強化・回復は数えない）',
    cell: (s, c) => formatInt(s.spellCasts),
  ),
  (title: 'MB', tooltip: null, cell: (s, c) => formatInt(s.mbDamage)),
  (title: 'MB 回数', tooltip: null, cell: (s, c) => formatInt(s.mbCount)),
  (title: 'MB 最大', tooltip: null, cell: (s, c) => formatInt(s.mbMax)),
  (title: '追加', tooltip: null, cell: (s, c) => formatInt(s.addDamage)),
  (title: '技連携', tooltip: null, cell: (s, c) => formatInt(s.scDamage)),
  (title: '回復', tooltip: null, cell: (s, c) => formatInt(s.heal)),
  (
    title: '被ダメージ',
    tooltip: '敵から受けたダメージ。見出しの行が見当たらない範囲攻撃の分は入らない',
    cell: (s, c) => formatInt(s.damageTaken),
  ),
  (title: '撃破', tooltip: null, cell: (s, c) => formatInt(s.defeats)),
  (title: '戦闘不能', tooltip: null, cell: (s, c) => formatInt(s.deaths)),
];

/// 設定画面で列を並べる分類と、その分類に入る列の見出し。隠せない列は入れない。
const summaryColumnGroups = [
  ('与ダメージ', ['割合', 'DPS']),
  ('通常攻撃', ['通常攻撃', '命中率', 'クリ率']),
  ('WS', ['WS 回数', 'WS 命中率', 'WS 平均', 'WS 最大']),
  ('魔法', ['魔法', '魔法回数', 'MB', 'MB 回数', 'MB 最大']),
  ('その他', ['追加', '技連携', '回復']),
  ('被弾・撃破', ['被ダメージ', '撃破', '戦闘不能']),
];

/// 設定で隠せない列。
const fixedSummaryColumns = {'名前', '与ダメージ'};

/// [hidden] に入っている列を除いた列。隠せない列は常に残す。
List<SummaryColumn> visibleSummaryColumns(Set<String> hidden) => [
  for (final c in summaryTableColumns)
    if (fixedSummaryColumns.contains(c.title) || !hidden.contains(c.title)) c,
];
