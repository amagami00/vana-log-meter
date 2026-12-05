import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:vana_log_core/vana_log_core.dart';

import 'actor_detail.dart';
import 'summary_columns.dart';

/// 画像に載せる表。[numeric] は右寄せにする列。
typedef SummaryImageTable = ({List<String> header, List<bool> numeric, List<List<String>> rows});

/// 何も入らない列（すべて 0 か「–」）でも残す列。
const _keep = {'名前', '与ダメージ', '割合', 'DPS'};

/// 集計表を画像用の文字列の表にする。画面の集計表と同じ書式にする。
/// 設定で隠した列（[hidden]）と、値が何もない列は省く（近接だけのパーティなら魔法・MB の列を出さない）。
SummaryImageTable summaryImageTable(
  List<ActorSummary> summaries,
  String Function(String) display, {
  Set<String> hidden = const {},
}) {
  final total = summaries.fold<int>(0, (a, s) => a + s.damage);
  final ctx = (total: total, display: display);
  final columns = visibleSummaryColumns(hidden);
  final rows = [
    for (final s in summaries) [for (final c in columns) c.cell(s, ctx)],
  ];
  final cols = [
    for (var i = 0; i < columns.length; i++)
      if (_keep.contains(columns[i].title) || rows.any((r) => r[i] != '0' && r[i] != '–')) i,
  ];
  return (
    header: [for (final i in cols) columns[i].title],
    numeric: [for (final i in cols) columns[i].title != '名前'],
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
const _bar = Color(0xFF3B6FD8);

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

/// 味方 1 人分の詳細（[sections]）を PNG に描く。配色と解像度は [renderSummaryImage] と同じ。
Future<Uint8List> renderActorDetailImage(
  List<DetailSection> sections, {
  required String title,
  String? subtitle,
  double pixelRatio = 2,
}) async {
  final painters = <TextPainter>[];
  TextPainter text(String s, {double size = 13, Color color = _ink, bool bold = false}) {
    final p = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
          fontSize: size,
          color: color,
          fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
          fontFeatures: const [ui.FontFeature.tabularFigures()],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painters.add(p);
    return p;
  }

  const pad = 24.0, gap = 16.0, rowHeight = 22.0, sectionGap = 14.0, barHeight = 6.0;
  const minWidth = 360.0;

  // 先に文字を組んで、必要な幅を測る。
  final titleP = text(title, size: 18, bold: true);
  final subP = subtitle == null || subtitle.isEmpty
      ? null
      : text(subtitle, size: 13, color: _muted);
  final laid = [
    for (final sec in sections)
      (
        head: text(sec.title, size: 13, color: _muted, bold: true),
        rows: [for (final (l, v) in sec.rows) (text(l, color: _muted), text(v))],
        bars: [
          for (final b in sec.bars)
            (
              text(b.label, size: 12),
              text('${formatInt(b.value)}（${formatPct(b.ratio)}）', size: 12),
              b.ratio.clamp(0.0, 1.0),
            ),
        ],
        table: sec.table == null
            ? null
            : [
                [for (final h in sec.table!.headers) text(h, size: 12, color: _muted)],
                for (final r in sec.table!.rows) [for (final c in r) text(c, size: 12)],
              ],
      ),
  ];
  var content = [minWidth, titleP.width, subP?.width ?? 0].reduce(math.max);
  final colWidths = <List<double>?>[];
  for (final sec in laid) {
    content = math.max(content, sec.head.width);
    for (final (l, v) in sec.rows) {
      content = math.max(content, l.width + gap + v.width);
    }
    for (final (l, v, _) in sec.bars) {
      content = math.max(content, l.width + gap + v.width);
    }
    final t = sec.table;
    if (t == null) {
      colWidths.add(null);
      continue;
    }
    final w = [
      for (var i = 0; i < t.first.length; i++) [for (final r in t) r[i].width].reduce(math.max),
    ];
    content = math.max(content, w.fold(0.0, (a, x) => a + x) + gap * (w.length - 1));
    colWidths.add(w);
  }

  // 高さを数える。
  var height = pad + titleP.height + (subP == null ? 0 : 4 + subP.height);
  for (final sec in laid) {
    height += sectionGap + rowHeight;
    height += rowHeight * sec.rows.length;
    height += (rowHeight + barHeight + 4) * sec.bars.length;
    if (sec.table != null) height += 6 + rowHeight * sec.table!.length;
  }
  height += pad;
  final width = content + pad * 2;

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..scale(pixelRatio);
  canvas.drawRect(Rect.fromLTWH(0, 0, width, height), Paint()..color = _background);
  titleP.paint(canvas, const Offset(pad, pad));
  subP?.paint(canvas, Offset(pad, pad + titleP.height + 4));
  var y = pad + titleP.height + (subP == null ? 0 : 4 + subP.height);
  final rule = Paint()
    ..color = _rule
    ..strokeWidth = 1;

  void line(TextPainter left, TextPainter right) {
    left.paint(canvas, Offset(pad, y + (rowHeight - left.height) / 2));
    right.paint(canvas, Offset(pad + content - right.width, y + (rowHeight - right.height) / 2));
    y += rowHeight;
  }

  for (final (si, sec) in laid.indexed) {
    y += sectionGap;
    sec.head.paint(canvas, Offset(pad, y + (rowHeight - sec.head.height) / 2));
    y += rowHeight;
    canvas.drawLine(Offset(pad, y - 2), Offset(pad + content, y - 2), rule);
    for (final (l, v) in sec.rows) {
      line(l, v);
    }
    for (final (l, v, ratio) in sec.bars) {
      line(l, v);
      final track = RRect.fromRectAndRadius(
        Rect.fromLTWH(pad, y, content, barHeight),
        const Radius.circular(3),
      );
      canvas.drawRRect(track, Paint()..color = _stripe);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(pad, y, content * ratio, barHeight),
          const Radius.circular(3),
        ),
        Paint()..color = _bar,
      );
      y += barHeight + 4;
    }
    final t = sec.table;
    if (t != null) {
      y += 6;
      final w = colWidths[si]!;
      // 名前の列に残りの幅を回す。
      final nameWidth = content - (w.skip(1).fold(0.0, (a, x) => a + x) + gap * (w.length - 1));
      for (final (ri, r) in t.indexed) {
        if (ri.isEven && ri > 0) {
          canvas.drawRect(
            Rect.fromLTWH(pad - 8, y, content + 16, rowHeight),
            Paint()..color = _stripe,
          );
        }
        var x = pad;
        for (var i = 0; i < r.length; i++) {
          final cw = i == 0 ? nameWidth : w[i];
          final p = r[i];
          final dx = i == 0 ? x : x + cw - p.width;
          p.paint(canvas, Offset(dx, y + (rowHeight - p.height) / 2));
          x += cw + gap;
        }
        y += rowHeight;
      }
    }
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
