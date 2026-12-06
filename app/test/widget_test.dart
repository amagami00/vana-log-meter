import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Scrollable;
import 'package:material_ui/material_ui.dart'
    show CheckboxMenuButton, ListView, OutlinedButton, Switch, SwitchListTile, TextField;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vana_log_core/vana_log_core.dart';
import 'package:vana_log_meter/main.dart';
import 'package:vana_log_meter/src/monitor.dart';
import 'package:vana_log_meter/src/multi_select.dart';
import 'package:vana_log_meter/src/settings.dart';

import '../../packages/vana_log_core/test/helpers.dart';

void main() {
  testWidgets('起動時はフォルダの選択を促す', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    final monitor = LogMonitor();
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    expect(find.text('「設定」タブでログのフォルダを選び、開始してください'), findsOneWidget);
    expect(find.text('開始'), findsOneWidget);
    expect(find.text('出力先'), findsNothing);

    // フォルダの選択と過去のログを読むかは「設定」タブにまとめる。
    await tester.tap(find.text('設定'));
    await tester.pumpAndSettle();
    expect(find.text('ログのフォルダ'), findsOneWidget);
    expect(find.text('開始時に過去のログも読む'), findsOneWidget);
    expect(find.text('出力先'), findsOneWidget);
    expect(find.text('生ログを記録する'), findsOneWidget);
    expect(find.text('集計 CSV も同時に書く'), findsOneWidget);
    monitor.dispose();
  });

  testWidgets('開始するとログを読んで集計表を出す', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_widget_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/1_0.log').writeAsBytesSync(
      logFile([lineBytes((mode: 0x14, msg: 1, line: 1, body: sjis('Aliceの攻撃→Goblinに、120ダメージ。')))]),
    );
    File('${dir.path}/1_0.log').setLastModifiedSync(DateTime(2026, 11, 19, 9, 8, 7));
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    settings.inputDir = dir.path;
    final monitor = LogMonitor();
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    await tester.tap(find.text('開始'));
    await tester.pump();
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('120'), findsWidgets);
    expect(find.text('停止'), findsOneWidget);
    expect(find.text('すべての敵'), findsOneWidget);

    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
      call,
    ) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    await tester.tap(find.text('集計をコピー'));
    await tester.pump();
    expect(copied, startsWith('名前\t与ダメージ'));
    expect(copied, contains('Alice\t120\t100.0%'));

    Uint8List? image;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('pasteboard'),
      (call) async {
        if (call.method != 'writeImage') return null;
        // Windows では PNG を一時ファイルに書き、そのパスを渡す。ほかの OS はバイト列を渡す。
        final args = call.arguments;
        image = args is Map
            ? File(args['fileName'] as String).readAsBytesSync()
            : args as Uint8List;
        return null;
      },
    );
    await tester.runAsync(() async {
      await tester.tap(find.text('画像でコピー'));
      // 描画は実時間で進むので、終わるまで待つ。
      for (var i = 0; i < 100 && image == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    expect(image?.take(4), [0x89, 0x50, 0x4E, 0x47]);

    await tester.tap(find.text('ログ'));
    await tester.pumpAndSettle();
    expect(find.text('Aliceの攻撃→Goblinに、120ダメージ。'), findsOneWidget);
    // 開始前から残っていた行は、ファイルの更新時刻を出す。
    expect(find.text('09:08:07'), findsOneWidget);
    monitor.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('集計表の行を押すとその人の詳細を出し、もう一度押すと閉じる', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_detail_');
    addTearDown(() => dir.deleteSync(recursive: true));
    var n = 0;
    List<int> l(String text, int mode, [int? msg]) =>
        lineBytes((mode: mode, msg: msg ?? ++n, line: ++n, body: sjis(text)));
    File('${dir.path}/1_0.log').writeAsBytesSync(
      logFile([
        l('Aliceの攻撃→Goblinに、100ダメージ。', 0x14),
        l('Aliceの攻撃→Goblinに、ミス。', 0x14),
        l('Aliceは、Fooの構え。', 0x14),
        l('Aliceは、Fooを実行。', 0x14, 50),
        l('→Goblinに、1000ダメージ。', 0x14, 50),
      ]),
    );
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    settings.inputDir = dir.path;
    final monitor = LogMonitor();
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    await tester.tap(find.text('開始'));
    await tester.pump();
    expect(find.text('与ダメージの内訳'), findsNothing);

    await tester.tap(find.text('Alice'));
    await tester.pump();
    expect(find.text('与ダメージの内訳'), findsOneWidget);
    expect(find.text('1 / 1'), findsOneWidget); // 通常攻撃の命中 / ミス
    expect(find.text('1,000（90.9%）'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Foo'),
      100,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('Foo'), findsOneWidget);

    await tester.tap(find.text('Alice').first);
    await tester.pump();
    expect(find.text('与ダメージの内訳'), findsNothing);
    monitor.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('敵と人をチェック付きメニューで複数選んで絞り込む', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_filter_');
    addTearDown(() => dir.deleteSync(recursive: true));
    var n = 0;
    List<int> l(String text, int mode) =>
        lineBytes((mode: mode, msg: ++n, line: n, body: sjis(text)));
    File('${dir.path}/1_0.log').writeAsBytesSync(
      logFile([
        l('Aliceの攻撃→Goblinに、100ダメージ。', 0x14),
        l('Bobの攻撃→Orcに、30ダメージ。', 0x19),
        l('Carolの攻撃→Koboldに、7ダメージ。', 0x19),
      ]),
    );
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    settings.inputDir = dir.path;
    final monitor = LogMonitor();
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    await tester.tap(find.text('開始'));
    await tester.pump();

    await tester.tap(find.text('すべての敵'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Goblin（100）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Orc（30）'));
    await tester.pumpAndSettle();
    List<double> tops() => [
      for (final t in ['Kobold（7）', 'Orc（30）', 'Goblin（100）']) tester.getTopLeft(find.text(t)).dy,
    ];
    // 開いている間は、選んでも並びを変えない（最後に戦った敵が先頭）。
    expect(tops(), orderedEquals(tops().toList()..sort()));
    // メニューは開いたまま。外を押して閉じる。
    await tester.tapAt(const Offset(1100, 700));
    await tester.pumpAndSettle();
    expect(find.text('Orc ほか 1 体'), findsOneWidget);
    // 開き直すと、選んだ敵が上に寄る（Orc・Goblin・Kobold の順）。
    await tester.tap(find.text('Orc ほか 1 体'));
    await tester.pumpAndSettle();
    final [kobold, orc, goblin] = tops();
    expect(orc, lessThan(goblin));
    expect(goblin, lessThan(kobold));
    await tester.tapAt(const Offset(1100, 700));
    await tester.pumpAndSettle();
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('Carol'), findsNothing);

    await tester.tap(find.text('すべての人'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckboxMenuButton, 'Bob'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(1100, 700));
    await tester.pumpAndSettle();
    expect(find.text('Alice'), findsNothing);
    expect(find.text('Bob'), findsNWidgets(2)); // ボタンと表
    // 割合は表示している人の合計に対して出す（絞る前の Bob は 23.1%）。
    expect(find.text('23.1%'), findsNothing);
    expect(find.text('100.0%'), findsWidgets);
    monitor.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  test('設定を保存し、ジョブ表記の空欄は捨てる', () async {
    SharedPreferences.setMockInitialValues({});
    final s = await Settings.load();
    s
      ..inputDir = '/x'
      ..jobs = {'A': '暗/侍', 'B': ' '};
    final again = await Settings.load();
    expect(again.inputDir, '/x');
    expect(again.jobs, {'A': '暗/侍'});
  });

  testWidgets('既定では生ログだけを書き、集計 CSV は書かない', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_rawonly_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/1_0.log').writeAsBytesSync(
      logFile([lineBytes((mode: 0x14, msg: 1, line: 1, body: sjis('Aliceの攻撃→Goblinに、120ダメージ。')))]),
    );
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    expect(settings.exportRaw, isTrue);
    expect(settings.exportEvents, isFalse);
    settings
      ..inputDir = dir.path
      ..outputDir = '${dir.path}/out';
    final monitor = LogMonitor();
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    await tester.tap(find.text('開始'));
    await tester.pump();
    final r = monitor.recorder!;
    expect(r.linesWritten, 1);
    expect(r.written, 0);
    expect(r.file.existsSync(), isFalse);
    expect(find.textContaining('-raw.tsv（生ログ 1 行）'), findsOneWidget);
    monitor.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('集計 CSV も同時に書く設定なら、読んだ事実を CSV に追記する', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_widget_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/1_0.log').writeAsBytesSync(
      logFile([lineBytes((mode: 0x14, msg: 1, line: 1, body: sjis('Aliceの攻撃→Goblinに、120ダメージ。')))]),
    );
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    settings
      ..inputDir = dir.path
      ..outputDir = '${dir.path}/out'
      ..exportEvents = true
      ..anonymize = true;
    final monitor = LogMonitor();
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    await tester.tap(find.text('開始'));
    await tester.pump();
    final r = monitor.recorder!;
    expect(r.written, 1);
    expect(find.textContaining('記録中: vanalog-'), findsOneWidget);
    final csv = r.file.readAsStringSync();
    // 名前を隠すのは画面だけ。CSV は実名で書く。
    expect(csv, contains('Alice'));
    expect(csv, isNot(contains('PC #1')));
    expect(find.text('PC #1'), findsOneWidget);
    await tester.tap(find.text('ファイルを区切る'));
    await tester.pump();
    expect(monitor.recorder, isNull);
    monitor.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('監視中は設定タブの項目を変えられない', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_lock_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/1_0.log').writeAsBytesSync(logFile([]));
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    settings.inputDir = dir.path;
    final monitor = LogMonitor();
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    await tester.tap(find.text('設定'));
    await tester.pumpAndSettle();
    // 上の欄（名前を隠すなど）は対象外。設定タブの中だけを見る。
    Finder inTab(Finder f) => find.descendant(of: find.byType(ListView), matching: f);
    bool enabled(bool on) =>
        tester
            .widgetList<Switch>(inTab(find.byType(Switch)))
            .every((s) => (s.onChanged != null) == on) &&
        tester
            .widgetList<OutlinedButton>(inTab(find.byType(OutlinedButton)))
            .every((b) => (b.onPressed != null) == on);
    bool allEnabled() => enabled(true);
    bool allDisabled() => enabled(false);
    expect(tester.widgetList(inTab(find.byType(Switch))).length, 4);
    expect(allEnabled(), isTrue);

    await tester.tap(find.text('開始'));
    await tester.pump();
    expect(find.text('監視中は変更できません。停止してから変更してください'), findsOneWidget);
    expect(allDisabled(), isTrue);

    await tester.tap(find.text('停止'));
    await tester.pump();
    expect(allEnabled(), isTrue);
    await tester.pump(const Duration(seconds: 1));
    monitor.dispose();
  });

  testWidgets('「名前を隠す」は文字を押しても切り替わる', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: LogMonitor()));
    expect(settings.anonymize, isFalse);
    await tester.tap(find.text('名前を隠す'));
    await tester.pump();
    expect(settings.anonymize, isTrue);
    await tester.tap(find.text('名前を隠す'));
    await tester.pump();
    expect(settings.anonymize, isFalse);
  });

  testWidgets('小さい窓でも、監視中の設定タブとフィルタのタブがはみ出さない', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_small_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/1_0.log').writeAsBytesSync(logFile([]));
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    settings.inputDir = dir.path;
    final monitor = LogMonitor();
    await tester.binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    await tester.tap(find.text('開始'));
    await tester.pump();
    await tester.tap(find.text('設定'));
    await tester.pumpAndSettle();
    expect(find.text('監視中は変更できません。停止してから変更してください'), findsOneWidget);
    // はみ出すと tester.takeException() に RenderFlex の例外が残る。
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('フィルタ').first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    monitor.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('年月日のフォルダに分ける設定なら、出力先の下の YYYYMMDD に書く', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_date_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/1_0.log').writeAsBytesSync(
      logFile([lineBytes((mode: 0x14, msg: 1, line: 1, body: sjis('Aliceの攻撃→Goblinに、120ダメージ。')))]),
    );
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    expect(settings.dateFolder, isFalse);
    settings
      ..inputDir = dir.path
      ..outputDir = '${dir.path}/out'
      ..dateFolder = true;
    final monitor = LogMonitor();
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    await tester.tap(find.text('開始'));
    await tester.pump();
    final r = monitor.recorder!;
    final day = r.stamp.substring(0, 8); // ファイル名の日時と同じ日付
    expect(r.linesFile.parent.path, '${dir.path}/out${Platform.pathSeparator}$day');
    expect(r.linesFile.existsSync(), isTrue);
    monitor.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('生ログを記録せず集計 CSV だけ書く設定なら、CSV だけ書く', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_noraw_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/1_0.log').writeAsBytesSync(
      logFile([lineBytes((mode: 0x14, msg: 1, line: 1, body: sjis('Aliceの攻撃→Goblinに、120ダメージ。')))]),
    );
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    expect(settings.exportRaw, isTrue);
    settings
      ..inputDir = dir.path
      ..outputDir = '${dir.path}/out'
      ..exportEvents = true
      ..exportRaw = false;
    final monitor = LogMonitor();
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    await tester.tap(find.text('開始'));
    await tester.pump();
    final r = monitor.recorder!;
    expect(r.file.existsSync(), isTrue);
    expect(r.linesFile.existsSync(), isFalse);
    expect(find.textContaining('生ログ'), findsNothing);
    monitor.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('書けなかった行は、停止や区切りの後も書けるまで書き直す', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_drain_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/1_0.log').writeAsBytesSync(
      logFile([lineBytes((mode: 0x14, msg: 1, line: 1, body: sjis('Aliceの攻撃→Goblinに、120ダメージ。')))]),
    );
    final out = Directory('${dir.path}/out');
    // 出力先の場所にファイルがあり、書けない（Excel で開いている状態の代わり）。
    File(out.path).writeAsStringSync('x');
    final monitor = LogMonitor()
      ..recorderFactory = (s, t) => CsvRecorder(directory: out, session: s, now: t);
    monitor.start(dir.path);
    final r = monitor.recorder!;
    expect(r.pending, 2); // CSV 1 行 + 戦闘の行 1 行
    monitor.stop();
    expect(monitor.recorder, isNull);
    expect(monitor.unsaved, 2);
    File(out.path).deleteSync();
    await tester.pump(const Duration(seconds: 1));
    expect(monitor.unsaved, 0);
    expect(r.written, 1);
    expect(r.linesWritten, 1);
    expect(r.file.readAsStringSync(), contains('120'));
    expect(r.linesFile.readAsStringSync(), contains('Alice'));
    monitor.dispose();
  });
  testWidgets('事実にならない戦闘の行だけでも、戦闘の行は書く', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_lines_only_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/1_0.log').writeAsBytesSync(
      logFile([lineBytes((mode: 0x14, msg: 1, line: 1, body: sjis('Aliceは、Fooの構え。')))]),
    );
    final out = Directory('${dir.path}/out');
    final monitor = LogMonitor()
      ..recorderFactory = (s, t) => CsvRecorder(directory: out, session: s, now: t);
    monitor.start(dir.path);
    final r = monitor.recorder!;
    expect(r.written, 0);
    expect(r.linesWritten, 1);
    expect(r.file.existsSync(), isFalse);
    expect(r.linesFile.readAsStringSync(), contains('Fooの構え'));
    monitor.stop();
    await tester.pump(const Duration(seconds: 1));
    monitor.dispose();
  });

  testWidgets('片方のファイルだけ書けないときは、書けた方を書いて残りを保留する', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_half_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/1_0.log').writeAsBytesSync(
      logFile([lineBytes((mode: 0x14, msg: 1, line: 1, body: sjis('Aliceの攻撃→Goblinに、120ダメージ。')))]),
    );
    final out = Directory('${dir.path}/out')..createSync();
    late CsvRecorder r;
    final monitor = LogMonitor()
      ..recorderFactory = (s, t) {
        r = CsvRecorder(directory: out, session: s, now: t);
        // 生ログの場所にフォルダがあり、書けない（開いたままの状態の代わり）。
        Directory(r.linesFile.path).createSync();
        return r;
      };
    monitor.start(dir.path);
    expect(r.written, 1);
    expect(r.linesWritten, 0);
    expect(r.pending, 1);
    expect(r.error, isNotNull);
    Directory(r.linesFile.path).deleteSync();
    await tester.pump(const Duration(seconds: 1));
    expect(r.pending, 0);
    expect(r.error, isNull);
    expect(r.linesWritten, 1);
    expect(r.written, 1);
    monitor
      ..stop()
      ..dispose();
  });

  testWidgets('ログのフォルダが無い・ログが無いときは画面で知らせる', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_folder_');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    settings.inputDir = '${dir.path}/gone';
    final monitor = LogMonitor();
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    expect(find.text('ログのフォルダ: フォルダが見つかりません。選び直してください'), findsOneWidget);
    await tester.tap(find.text('開始'));
    await tester.pump();
    expect(monitor.running, isFalse);

    // 親のフォルダを選んだ（ログは中のフォルダにある）。
    Directory('${dir.path}/Alice').createSync();
    File('${dir.path}/Alice/1_0.log').writeAsBytesSync(logFile([]));
    settings.inputDir = dir.path;
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    expect(find.textContaining('中のフォルダを選んでください'), findsOneWidget);

    // ウィンドウ 1 のログだけでもよい。
    settings.inputDir = '${dir.path}/Alice';
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    expect(find.textContaining('ありません'), findsNothing);
    monitor.dispose();
  });

  testWidgets('両方のウィンドウを重複なく集計し、1 つの CSV に書く', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_both_');
    addTearDown(() => dir.deleteSync(recursive: true));
    // メッセージ 1 は両方に、2 はウィンドウ 2 だけに出る。行番号はウィンドウごとに違う。
    File('${dir.path}/1_0.log').writeAsBytesSync(
      logFile([lineBytes((mode: 0x14, msg: 1, line: 10, body: sjis('Aliceの攻撃→Goblinに、120ダメージ。')))]),
    );
    File('${dir.path}/2_0.log').writeAsBytesSync(
      logFile([
        lineBytes((mode: 0x14, msg: 1, line: 5, body: sjis('Aliceの攻撃→Goblinに、120ダメージ。'))),
        lineBytes((mode: 0x14, msg: 2, line: 6, body: sjis('Aliceの攻撃→Goblinに、30ダメージ。'))),
      ]),
    );
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    settings
      ..inputDir = dir.path
      ..outputDir = '${dir.path}/out'
      ..exportEvents = true;
    final monitor = LogMonitor();
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    await tester.tap(find.text('開始'));
    await tester.pump();
    expect(monitor.session!.summary.summaries().single.damage, 150);
    expect(monitor.recorder!.written, 2);
    expect(monitor.recorder!.file.path, endsWith('-events.csv'));
    monitor.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  test('絞り込みは大小・全角半角・ひらがなとカタカナを区別しない', () {
    expect(normalizeForSearch('ＧＯＢ'), normalizeForSearch('gob'));
    expect(normalizeForSearch('ごぶりん'), normalizeForSearch('ゴブリン'));
    expect(normalizeForSearch('Goblin').contains(normalizeForSearch('lin')), isTrue);
  });

  testWidgets('敵のメニューは入力した文字列で絞り込める', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_search_');
    addTearDown(() => dir.deleteSync(recursive: true));
    var n = 0;
    List<int> l(String text) => lineBytes((mode: 0x14, msg: ++n, line: n, body: sjis(text)));
    File('${dir.path}/1_0.log').writeAsBytesSync(
      logFile([
        l('Aliceの攻撃→Goblinに、100ダメージ。'),
        l('Aliceの攻撃→Orcに、30ダメージ。'),
        l('Aliceの攻撃→Koboldに、7ダメージ。'),
      ]),
    );
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    settings.inputDir = dir.path;
    final monitor = LogMonitor();
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    await tester.tap(find.text('開始'));
    await tester.pump();

    await tester.tap(find.text('すべての敵'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'GOB');
    await tester.pumpAndSettle();
    expect(find.text('Goblin（100）'), findsOneWidget);
    expect(find.text('Orc（30）'), findsNothing);
    await tester.tap(find.text('Goblin（100）'));
    await tester.pumpAndSettle();

    // 選んだ項目は、絞り込みに合わなくても残す。
    await tester.enterText(find.byType(TextField), 'ｏｒｃ');
    await tester.pumpAndSettle();
    expect(find.text('Goblin（100）'), findsOneWidget);
    expect(find.text('Orc（30）'), findsOneWidget);
    expect(find.text('Kobold（7）'), findsNothing);
    await tester.enterText(find.byType(TextField), 'xyz');
    await tester.pumpAndSettle();
    expect(find.text('Orc（30）'), findsNothing);

    // 閉じると入力は消え、次に開いたときはすべてを出す。
    await tester.tapAt(const Offset(1100, 700));
    await tester.pumpAndSettle();
    expect(find.text('Goblin'), findsWidgets);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Goblin'));
    await tester.pumpAndSettle();
    expect(find.text('Kobold（7）'), findsOneWidget);
    monitor.stop();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('フィルタのタブでセットを ON にすると、その敵で絞り込む', (tester) async {
    final dir = Directory.systemTemp.createTempSync('vana_log_sets_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final logs = Directory('${dir.path}/logs')..createSync();
    final filters = Directory('${dir.path}/filters')..createSync();
    var n = 0;
    List<int> l(String text, int mode) =>
        lineBytes((mode: mode, msg: ++n, line: n, body: sjis(text)));
    File('${logs.path}/1_0.log').writeAsBytesSync(
      logFile([l('Aliceの攻撃→Goblinに、100ダメージ。', 0x14), l('Bobの攻撃→Orcに、30ダメージ。', 0x19)]),
    );
    File('${filters.path}/a.json')
        .writeAsStringSync('{"name": "ゴブリン類", "enemies": ["Goblin", "Ghatjot"]}');
    File('${filters.path}/b.json').writeAsStringSync('{');
    File('${filters.path}/c.json')
        .writeAsStringSync('{"name": "Goblin だけ", "enemies": ["Goblin"]}');
    SharedPreferences.setMockInitialValues({});
    final settings = await Settings.load();
    settings.inputDir = logs.path;
    settings.filterDir = filters.path;
    final monitor = LogMonitor();
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(VanaLogMeterApp(settings: settings, monitor: monitor));
    await tester.tap(find.text('開始'));
    await tester.pump();
    expect(find.text('Bob'), findsOneWidget);

    await tester.tap(find.text('フィルタ').last);
    await tester.pumpAndSettle();
    expect(find.text('ゴブリン類'), findsOneWidget);
    expect(find.textContaining('ログに出ている敵: 1 / 2 体'), findsOneWidget);
    expect(find.text('b.json'), findsOneWidget);

    await tester.tap(find.text('ゴブリン類'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('集計'));
    await tester.pumpAndSettle();
    expect(find.text('Goblin'), findsOneWidget); // 敵のメニューのボタン
    expect(find.text('Bob'), findsNothing);

    // 含まれるセットも ON に見え、それを OFF にすると含む側も OFF になる。
    await tester.tap(find.text('フィルタ').last);
    await tester.pumpAndSettle();
    Switch switchOf(String name) => tester.widget<Switch>(
      find.descendant(
        of: find.ancestor(of: find.text(name), matching: find.byType(SwitchListTile)),
        matching: find.byType(Switch),
      ),
    );
    expect(switchOf('Goblin だけ').value, isTrue);
    await tester.tap(find.text('Goblin だけ'));
    await tester.pumpAndSettle();
    expect(switchOf('Goblin だけ').value, isFalse);
    expect(switchOf('ゴブリン類').value, isFalse);
    await tester.tap(find.text('集計'));
    await tester.pumpAndSettle();
    expect(find.text('すべての敵'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);

    // セットに入っている敵は、選んでいなくてもメニューの上に寄せる（最後に戦ったのは Orc）。
    await tester.tap(find.text('すべての敵'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('Goblin（100）')).dy,
      lessThan(tester.getTopLeft(find.text('Orc（30）')).dy),
    );
    await tester.tapAt(const Offset(1100, 700));
    await tester.pumpAndSettle();
    monitor.stop();
    await tester.pump(const Duration(seconds: 1));
  });
}
