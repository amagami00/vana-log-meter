import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:vana_log_core/vana_log_core.dart';

import 'actor_detail.dart';

/// 画像に載せる表。[numeric] は右寄せにする列。
typedef SummaryImageTable = ({List<String> header, List<bool> numeric, List<List<String>> rows});

/// 何も入らない列（すべて 0 か「–」）を省いても、残す列の数。名前・与ダメージ・割合・DPS。
const _keep = 4;

/// 集計表を画像用の文字列の表にする。画面の集計表と同じ書式で、値が何もない列は省く
/// （近接だけのパーティなら魔法・MB の列を出さない）。
SummaryImageTable summaryImageTable(List<ActorSummary> summaries, String Function(String) display) {
  final total = summaries.fold<int>(0, (a, s) => a + s.damage);
  final rows = [
    for (final s in summaries)
      [
        display(s.name),
        formatInt(s.damage),
        total == 0 ? '–' : formatPct(s.damage / total),
        s.dps == null ? '–' : s.dps!.toStringAsFixed(1),
        formatInt(s.meleeDamage),
        formatPct(s.accuracy),
        formatPct(s.critRate),
        formatInt(s.wsCount),
        s.wsAverage == null ? '–' : formatInt(s.wsAverage!.round()),
        formatInt(s.wsMax),
        formatInt(s.spellDamage),
        formatInt(s.mbDamage),
        formatInt(s.mbCount),
        formatInt(s.mbMax),
        formatInt(s.addDamage),
        formatInt(s.scDamage),
        formatInt(s.heal),
        formatInt(s.damageTaken),
        formatInt(s.defeats),
        formatInt(s.deaths),
      ],
  ];
  final cols = [
    for (var i = 0; i < summaryColumns.length; i++)
      if (i < _keep || rows.any((r) => r[i] != '0' && r[i] != '–')) i,
  ];
  return (
    header: [for (final i in cols) summaryColumns[i]],
    numeric: [for (final i in cols) i != 0],
    rows: [
      for (final r in rows) [for (final i in cols) r[i]],
    ],
  );
}

/// 画像の見出しの 1 行目。敵を選んでいなければ「すべての敵」。多いときは 3 体まで書く。
String summaryImageTitle(Iterable<String> enemies) {
  final list = enemies.toList();
  if (list.isEmpty) return 'すべての敵';
  if (list.length <= 3) return list.join('、');
  return '${list.take(3).join('、')} ほか ${list.length - 3} 体';
}

/// 画像の見出しの 2 行目。戦闘時間（測れていなければ省く）と人数。
String summaryImageSubtitle(Duration time, int people) =>
    [if (time > Duration.zero) '戦闘時間 ${formatDuration(time)}', '$people 人'].join('　');

const _background = Color(0xFFFFFFFF);
const _stripe = Color(0xFFF3F5F8);
const _ink = Color(0xFF1F2328);
const _muted = Color(0xFF59636E);
const _rule = Color(0xFFD1D9E0);

/// [table] を PNG に描く。画面の配色に関係なく、白地に黒の文字で描く（どこに貼っても読めるように）。
/// [pixelRatio] 倍の解像度で描き、文字をにじませない。
Future<Uint8List> renderSummaryImage(
  SummaryImageTable table, {
  required String title,
  String? subtitle,
  double pixelRatio = 2,
}) async {
  final painters = <TextPainter>[];
  TextPainter text(String s, {double size = 14, Color color = _ink, bool bold = false}) {
    final p = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
          fontSize: size,
          color: color,
          fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
          // 数字の幅を揃え、桁が縦に並ぶようにする。
          fontFeatures: const [ui.FontFeature.tabularFigures()],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painters.add(p);
    return p;
  }

  const pad = 24.0, gap = 20.0, rowHeight = 30.0, headGap = 16.0;
  final titleP = text(title, size: 18, bold: true);
  final subP = subtitle == null || subtitle.isEmpty
      ? null
      : text(subtitle, size: 13, color: _muted);
  final head = [for (final h in table.header) text(h, size: 13, color: _muted, bold: true)];
  final cells = [
    for (final r in table.rows) [for (final c in r) text(c)],
  ];
  final widths = [
    for (var i = 0; i < head.length; i++)
      [head[i].width, for (final r in cells) r[i].width].reduce(math.max),
  ];
  final tableWidth = widths.fold(0.0, (a, w) => a + w) + gap * (widths.length - 1);
  final width = [tableWidth, titleP.width, subP?.width ?? 0].reduce(math.max) + pad * 2;
  final titleHeight = titleP.height + (subP == null ? 0 : 4 + subP.height);
  final tableTop = pad + titleHeight + headGap;
  final height = tableTop + rowHeight * (cells.length + 1) + pad;

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..scale(pixelRatio);
  canvas.drawRect(Rect.fromLTWH(0, 0, width, height), Paint()..color = _background);
  titleP.paint(canvas, const Offset(pad, pad));
  subP?.paint(canvas, Offset(pad, pad + titleP.height + 4));

  void drawRow(List<TextPainter> row, double top) {
    var x = pad;
    for (var i = 0; i < row.length; i++) {
      final p = row[i];
      final dx = table.numeric[i] ? x + widths[i] - p.width : x;
      p.paint(canvas, Offset(dx, top + (rowHeight - p.height) / 2));
      x += widths[i] + gap;
    }
  }

  final rule = Paint()
    ..color = _rule
    ..strokeWidth = 1;
  drawRow(head, tableTop);
  canvas.drawLine(
    Offset(pad, tableTop + rowHeight),
    Offset(pad + tableWidth, tableTop + rowHeight),
    rule,
  );
  for (final (i, row) in cells.indexed) {
    final top = tableTop + rowHeight * (i + 1);
    if (i.isOdd) {
      canvas.drawRect(
        Rect.fromLTWH(pad - 8, top, tableWidth + 16, rowHeight),
        Paint()..color = _stripe,
      );
    }
    drawRow(row, top);
  }

  final picture = recorder.endRecording();
  final image = await picture.toImage((width * pixelRatio).ceil(), (height * pixelRatio).ceil());
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
    picture.dispose();
    for (final p in painters) {
      p.dispose();
    }
  }
}
