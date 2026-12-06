import 'dart:io';
import 'dart:typed_data';

import 'log_file.dart';

final _logFileName = RegExp(r'^([12])_(\d{1,2})\.log$');

/// ログファイル名（`1_0.log` など）からウィンドウ番号とファイル番号を取り出す。
/// 対象外の名前なら null。
({int window, int fileIndex})? parseLogFileName(String name) {
  final m = _logFileName.firstMatch(name);
  if (m == null) return null;
  final index = int.parse(m.group(2)!);
  if (index >= filesPerWindow) return null;
  return (window: int.parse(m.group(1)!), fileIndex: index);
}

/// 読み込んだ行をウィンドウごとに行番号で重複なく保持する。
///
/// ゲームは 20 ファイルを順に上書きするので、同じファイルを何度読み直しても
/// 新しい行だけを [ingest] が返す。上書きでファイルから消えた行は捨てる
/// （もう読まれないので重複の判定に要らない）。保持する行は最大でファイル 20 個分。
class LogStore {
  final Map<int, Map<int, LogLine>> _windows = {};

  /// ファイルごとの、そのファイルから取り込んだ行番号。上書きで消えた行を捨てるのに使う。
  final Map<(int, int), Set<int>> _files = {};
  int incomplete = 0;
  int malformed = 0;

  /// [ingestDirectory] で最後に読んだ、ファイル（ウィンドウ, ファイル番号）ごとの更新時刻。
  /// ゲームは 50 行ごとにファイルを書くため、開始前から残っていた行の時刻の目安になる。
  final Map<(int, int), DateTime> modifiedAt = {};

  /// [ingestDirectory] を 1 回でも呼んだか。
  bool _ingested = false;

  /// 保持している行の数（全ウィンドウ）。
  int get size => _windows.values.fold(0, (a, m) => a + m.length);

  /// ファイル 1 つ分のバイト列を取り込み、初めて見た行を行番号順に返す。
  List<LogLine> ingest(Uint8List bytes, {required int window, required int fileIndex}) {
    final result = parseLogFile(bytes, window: window, fileIndex: fileIndex);
    incomplete += result.incomplete;
    malformed += result.malformed;
    final seen = _windows.putIfAbsent(window, () => {});
    final present = <int>{};
    final added = <LogLine>[];
    var replaced = false;
    for (final line in result.lines) {
      present.add(line.lineNo);
      final old = seen[line.lineNo];
      if (old != null) {
        // ゲームは起動のたびに行番号を 0 から数え直す。前のセッションの行が残るファイルに
        // 同じ行番号で別の内容が書かれたら、新しい行として扱う。
        if (old.text == line.text && old.messageId == line.messageId) continue;
        replaced = true;
      }
      seen[line.lineNo] = line;
      added.add(line);
    }
    // このファイルから取り込んだのに、いまは無い行（上書きで消えた行）を捨てる。
    // 上書きの証拠は「前に無かった行番号がある」か「同じ行番号の内容が変わった」こと。
    // 空や途中で切れた読み込みでは捨てない（捨てると次に全体を読んだとき、同じ行を
    // 新しい行として返してしまう）。別のファイルが持つ同じ行番号の行は残す。
    final owned = _files[(window, fileIndex)] ?? const <int>{};
    final overwritten = replaced || (owned.isNotEmpty && present.any((n) => !owned.contains(n)));
    if (overwritten) {
      for (final n in owned.difference(present)) {
        if (seen[n]?.fileIndex == fileIndex) seen.remove(n);
      }
    }
    _files[(window, fileIndex)] = {
      if (!overwritten) ...owned,
      for (final n in present)
        if (seen[n]?.fileIndex == fileIndex) n,
    };
    added.sort((a, b) => a.lineNo.compareTo(b.lineNo));
    return added;
  }

  /// 最新のファイルよりこれ以上古いファイルは、前回の起動の残りかどうかを調べる。
  static const staleAge = Duration(minutes: 1);

  /// ディレクトリ内のログファイルをすべて取り込み、初めて見た行を返す。
  /// 並びはウィンドウ→行番号の順。
  ///
  /// ゲームは起動のたびに行番号を 0 から数え直し、前回の起動のファイルはまだ上書きして
  /// いない番号の分だけ残る。そこでウィンドウごとに、更新時刻が最新のファイルの最大の
  /// 行番号を今回の最新の行とし、それより大きい行番号を持つ古いファイル（最新より
  /// [staleAge] 以上前）の行は返さない。返さなかった行も取り込み済みとして覚えるので、
  /// 今回の起動がそのファイルを上書きすれば、新しい行として返す。
  ///
  /// この判定は 1 回目の読み込みだけで行う。それ以降に増えた行は、いま動いているゲームが
  /// 書いたものだからである。Windows では書き込み直後のファイルの更新時刻が前回の
  /// 上書き時のまま見えることがあり、2 回目以降も判定すると、今回の行を捨ててしまう。
  List<LogLine> ingestDirectory(Directory dir) {
    final first = !_ingested;
    _ingested = true;
    final added = <LogLine>[];
    final modified = <(int, int), DateTime>{};
    for (final entity in dir.listSync()) {
      if (entity is! File) continue;
      final id = parseLogFileName(entity.uri.pathSegments.last);
      if (id == null) continue;
      final Uint8List bytes;
      try {
        modified[(id.window, id.fileIndex)] = entity.lastModifiedSync();
        bytes = entity.readAsBytesSync();
      } on FileSystemException {
        // ゲームが書き込み中でロックしている場合がある。次の読み直しで拾う。
        continue;
      }
      added.addAll(ingest(bytes, window: id.window, fileIndex: id.fileIndex));
    }
    modifiedAt.addAll(modified);
    if (first) {
      final stale = _staleFiles(modified);
      added.removeWhere((l) => stale.contains((l.window, l.fileIndex)));
    }
    added.sort((a, b) {
      final w = a.window.compareTo(b.window);
      return w != 0 ? w : a.lineNo.compareTo(b.lineNo);
    });
    return added;
  }

  /// 前回の起動の残りと判断したファイル（ウィンドウ, ファイル番号）。
  Set<(int, int)> _staleFiles(Map<(int, int), DateTime> modified) {
    int? maxLine((int, int) file) {
      final lines = _files[file];
      return lines == null || lines.isEmpty ? null : lines.reduce((a, b) => a > b ? a : b);
    }

    final stale = <(int, int)>{};
    for (final window in {for (final f in modified.keys) f.$1}) {
      final files = [
        for (final f in modified.keys)
          if (f.$1 == window && maxLine(f) != null) f,
      ];
      if (files.isEmpty) continue;
      final newest = files.reduce((a, b) => modified[a]!.isAfter(modified[b]!) ? a : b);
      final latestLine = maxLine(newest)!;
      final cutoff = modified[newest]!.subtract(staleAge);
      for (final f in files) {
        if (modified[f]!.isBefore(cutoff) && maxLine(f)! > latestLine) stale.add(f);
      }
    }
    return stale;
  }

  /// 指定ウィンドウの保持している行を行番号順に返す。
  List<LogLine> linesOf(int window) {
    final lines = (_windows[window] ?? const {}).values.toList()
      ..sort((a, b) => a.lineNo.compareTo(b.lineNo));
    return lines;
  }

  Iterable<int> get windows => _windows.keys;
}
