import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pasteboard/pasteboard.dart';
import 'package:vana_log_core/vana_log_core.dart';

import 'actor_detail.dart';
import 'filter_sets_tab.dart';
import 'jobs_dialog.dart';
import 'monitor.dart';
import 'multi_select.dart';
import 'settings.dart';
import 'summary_columns.dart';
import 'summary_image.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.settings, required this.monitor});

  final Settings settings;
  final LogMonitor monitor;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  Settings get _s => widget.settings;
  LogMonitor get _m => widget.monitor;

  @override
  void initState() {
    super.initState();
    _m.addListener(_changed);
    _m.recorderFactory = _newRecorder;
    _reloadFilters();
  }

  @override
  void dispose() {
    _m.removeListener(_changed);
    _m.recorderFactory = null;
    super.dispose();
  }

  void _changed() => setState(() {});

  /// 集計を絞り込む敵と味方。空ならすべて。
  Set<String> _enemies = {};
  Set<String> _people = {};

  /// フィルタのフォルダを読んだ結果。フォルダが未選択なら null。
  FilterSetLoad? _filterLoad;

  /// フィルタのフォルダを読み直す。監視中の再描画では読まない（選択時と「読み直す」だけ）。
  void _reloadFilters() {
    final dir = _s.filterDir;
    final load = dir == null ? null : loadFilterSets(Directory(dir));
    if (mounted) setState(() => _filterLoad = load);
  }

  Future<void> _pickFilterDir() async {
    final dir = await getDirectoryPath(initialDirectory: _s.filterDir, confirmButtonText: '選択');
    if (dir == null) return;
    _s.filterDir = dir;
    _reloadFilters();
  }

  /// セットの敵を絞り込みに加える・外す。外すときは、ほかのセットと重なる敵も外す
  /// （残すと、ほかのセットに含まれるセットを OFF にできない）。
  void _toggleSet(FilterSet set, bool on) => setState(
    () => _enemies = on ? {..._enemies, ...set.enemies} : _enemies.difference(set.enemies.toSet()),
  );

  /// 詳細を開いている味方（実名）。null なら閉じている。
  String? _selected;

  /// 開いた CSV の集計。null なら監視の集計を出す。
  RecordedLog? _loaded;

  /// 開いている生ログの TSV のパス。CSV を開いているときと、何も開いていないときは null。
  String? _loadedRawPath;

  /// 開いている CSV の集計か、表示しているウィンドウの監視の集計。どちらもなければ null。
  _View? get _view {
    final l = _loaded;
    if (l != null) {
      return (
        summary: l.summary,
        roster: l.roster,
        // 名前を隠して書いた CSV の表記（「戦/侍 #1」など）は、名前として扱わない。
        names: l.names.where((n) => !isMaskedLabel(n)),
        lines: l.combatLines,
      );
    }
    final s = _m.session;
    if (s == null) return null;
    return (summary: s.summary, roster: s.roster, names: s.names, lines: s.combatLines);
  }

  /// 記録した CSV か生ログの TSV を開いて集計を出す。監視中は開けない。
  /// 複数のファイルは合算しない（開始のたびに残っている行を書き直すため、合算すると二重に数える）。
  Future<void> _openCsv() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: '記録（CSV・生ログの TSV）', extensions: ['csv', 'tsv']),
      ],
      initialDirectory: _s.outputDir,
      confirmButtonText: '開く',
    );
    if (file == null || _m.running) return;
    try {
      final (log, isRaw) = await compute(_loadCsv, file.path);
      if (!mounted || _m.running) return;
      setState(() {
        _loaded = log;
        _loadedRawPath = isRaw ? file.path : null;
      });
    } on FormatException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('開けません（${e.message}）')));
    }
  }

  void _closeCsv() => setState(() {
    _loaded = null;
    _loadedRawPath = null;
  });

  /// 開いている生ログを解釈し直し、集計 CSV を書き出す。書き出す先は保存のダイアログで選ぶ。
  Future<void> _exportEventsCsv() async {
    final src = _loadedRawPath;
    if (src == null) return;
    final name = eventsCsvNameFor(File(src).uri.pathSegments.last);
    final dest = await getSaveLocation(
      acceptedTypeGroups: const [
        XTypeGroup(label: '集計 CSV', extensions: ['csv']),
      ],
      initialDirectory: File(src).parent.path,
      suggestedName: name.csvName,
      confirmButtonText: '書き出す',
    );
    if (dest == null || !mounted) return;
    // 前の通知（「開けません」など）が残っていても、結果はすぐ出す。
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    try {
      await compute(_writeEventsCsv, (src: src, dest: dest.path));
      messenger.showSnackBar(
        SnackBar(content: Text('集計 CSV を書き出しました: ${File(dest.path).uri.pathSegments.last}')),
      );
    } on FormatException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('書き出せません（${e.message}）')));
    }
  }

  Future<void> _pickInput() async {
    final dir = await getDirectoryPath(initialDirectory: _s.inputDir, confirmButtonText: '選択');
    if (dir == null || _m.running) return;
    setState(() => _s.inputDir = dir);
  }

  Future<void> _pickOutput() async {
    final dir = await getDirectoryPath(initialDirectory: _s.outputDir, confirmButtonText: '選択');
    if (dir == null || _m.running) return;
    setState(() => _s.outputDir = dir);
  }

  void _toggle() {
    final dir = _s.inputDir;
    if (_m.running) {
      _m.stop();
    } else if (dir != null) {
      _loaded = null;
      _loadedRawPath = null;
      _m.start(dir, includePast: _s.includePast);
    }
  }

  /// ログのフォルダの問題。問題がなければ null。[missing] はフォルダ自体が無いか。
  ({String message, bool missing})? _folderProblem() {
    final dir = _s.inputDir;
    if (dir == null) return null;
    final folder = Directory(dir);
    if (!folder.existsSync()) {
      return (message: 'フォルダが見つかりません。選び直してください', missing: true);
    }
    final List<FileSystemEntity> entries;
    try {
      entries = folder.listSync();
    } on FileSystemException catch (e) {
      return (message: 'フォルダを読めません: ${e.message}', missing: false);
    }
    if (entries.any((e) => e is File && parseLogFileName(e.uri.pathSegments.last) != null)) {
      return null;
    }
    bool hasLogs(Directory d) {
      try {
        return d.listSync().any(
          (e) => e is File && parseLogFileName(e.uri.pathSegments.last) != null,
        );
      } on FileSystemException {
        return false;
      }
    }

    final nested = entries.whereType<Directory>().any(hasLogs);
    return (
      message: nested
          ? 'このフォルダにログ（1_*.log / 2_*.log）がありません。中のフォルダを選んでください'
          : 'このフォルダにログ（1_*.log / 2_*.log）がありません',
      missing: false,
    );
  }

  /// 新しい記録先。出力先が未選択か、生ログも集計 CSV も書かない設定なら null。
  CsvRecorder? _newRecorder(LogSession session, DateTime startedAt) {
    final out = _s.outputDir;
    if (!_s.exportRaw && !_s.exportEvents || out == null) return null;
    // 日付はファイルを区切った時刻で決める（ファイル名の日時と揃える）。日をまたいでも移らない。
    final d = startedAt;
    final day = '${d.year}${'${d.month}'.padLeft(2, '0')}${'${d.day}'.padLeft(2, '0')}';
    return CsvRecorder(
      directory: Directory(_s.dateFolder ? '$out${Platform.pathSeparator}$day' : out),
      session: session,
      writeEvents: _s.exportEvents,
      writeLines: _s.exportRaw,
      // 名前を隠すのは画面だけ。記録は実名で書く。
      now: startedAt,
    );
  }

  /// 画面の名前の置き換え。名前を隠さないなら null。
  NameMasker? _masker() {
    final view = _view;
    if (!_s.anonymize || view == null) return null;
    return NameMasker(jobs: _s.jobs)..learnNames(view.names, view.roster);
  }

  Future<void> _copySummary(List<ActorSummary> summaries, NameMasker? masker) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: summaryToTsv(summaries, display: masker?.display)));
    messenger.showSnackBar(const SnackBar(content: Text('集計をコピーしました（表計算ソフトに貼れます）')));
  }

  /// 集計表を画像にしてクリップボードに入れる（X などに貼る用）。名前は画面と同じ表記にする。
  Future<void> _copySummaryImage(
    List<ActorSummary> summaries,
    String Function(String) display, {
    required String title,
    required String subtitle,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final png = await renderSummaryImage(
        summaryImageTable(summaries, display, hidden: _s.hiddenColumns),
        title: title,
        subtitle: subtitle,
      );
      await Pasteboard.writeImage(png);
      messenger.showSnackBar(const SnackBar(content: Text('集計を画像でコピーしました（X などに貼れます）')));
    } on Object catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('画像をコピーできませんでした: $e')));
    }
  }

  /// 選んだ人の詳細をテキストでコピーする（チャットなどに貼る用）。
  Future<void> _copyDetail(String title, List<DetailSection> sections) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: actorDetailText(title, sections)));
    messenger.showSnackBar(const SnackBar(content: Text('詳細をコピーしました')));
  }

  /// 選んだ人の詳細を画像にしてクリップボードに入れる。名前は画面と同じ表記にする。
  Future<void> _copyDetailImage(
    List<DetailSection> sections, {
    required String title,
    required String subtitle,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final png = await renderActorDetailImage(sections, title: title, subtitle: subtitle);
      await Pasteboard.writeImage(png);
      messenger.showSnackBar(const SnackBar(content: Text('詳細を画像でコピーしました（X などに貼れます）')));
    } on Object catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('画像をコピーできませんでした: $e')));
    }
  }

  Future<void> _editJobs() async {
    final view = _view;
    // 入力するのは味方（PC）だけ。敵や判定できない名前は出さない。
    final names = view == null ? <String>[] : view.names.where(view.roster.isAlly).toList();
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => JobsDialog(names: names, jobs: _s.jobs),
    );
    if (result != null) setState(() => _s.jobs = result);
  }

  @override
  Widget build(BuildContext context) {
    final view = _view;
    final masker = _masker();
    final enemies = view?.summary.enemies() ?? <({String name, int damage})>[];
    final chosenEnemies = _enemies.intersection({for (final e in enemies) e.name});
    final scoped =
        view?.summary.summaries(enemies: chosenEnemies.isEmpty ? null : chosenEnemies) ??
        <ActorSummary>[];
    // 選んだ敵との戦闘時間（詳細・画像・ステータスバーで同じ値を出す）。
    final time =
        view?.summary.timeOf(enemies: chosenEnemies.isEmpty ? null : chosenEnemies) ??
        Duration.zero;
    final chosenPeople = _people.intersection({for (final s in scoped) s.name});
    // 割合は表示している人の合計に対して出す（コピーも同じ）。
    final summaries = chosenPeople.isEmpty
        ? scoped
        : [
            for (final s in scoped)
              if (chosenPeople.contains(s.name)) s,
          ];
    final display = masker?.display ?? (String n) => n;
    // 絞り込みで表から消えた人の詳細は閉じる。
    final selected = summaries.where((s) => s.name == _selected).firstOrNull;
    final total = summaries.fold<int>(0, (a, s) => a + s.damage);
    final folderProblem = _folderProblem();
    final locked = _m.running;
    final emptyMessage = _loaded != null
        ? 'この記録に集計できる戦闘はありません'
        : view == null
        ? '「設定」タブでログのフォルダを選び、開始してください'
        : 'まだ戦闘の記録がありません';

    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(title: const Text('vana-log-meter')),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      FilledButton.icon(
                        // 監視中は止められるようにする。フォルダが無いときは開始させない。
                        onPressed:
                            _m.running ||
                                (_s.inputDir != null && !(folderProblem?.missing ?? false))
                            ? _toggle
                            : null,
                        icon: Icon(_m.running ? Icons.stop : Icons.play_arrow),
                        label: Text(_m.running ? '停止' : '開始'),
                      ),
                      Tooltip(
                        message: 'いまの集計を捨て、この後に出た行だけを数え直す',
                        child: OutlinedButton.icon(
                          onPressed: _m.session == null || _loaded != null ? null : _m.reset,
                          icon: const Icon(Icons.restart_alt),
                          label: const Text('ここから集計'),
                        ),
                      ),
                      Tooltip(
                        message: '記録した CSV か生ログの TSV を開いて集計を見る。停止中だけ使える',
                        child: OutlinedButton.icon(
                          onPressed: _m.running ? null : _openCsv,
                          icon: const Icon(Icons.file_open_outlined),
                          label: const Text('記録を開く…'),
                        ),
                      ),
                      if (_loadedRawPath != null)
                        Tooltip(
                          message: '開いている生ログを解釈し直して、集計 CSV を書き出す',
                          child: OutlinedButton.icon(
                            onPressed: _exportEventsCsv,
                            icon: const Icon(Icons.table_view_outlined),
                            label: const Text('集計 CSV を書き出す…'),
                          ),
                        ),
                      if (_loaded != null)
                        TextButton.icon(
                          onPressed: _closeCsv,
                          icon: const Icon(Icons.close),
                          label: const Text('記録を閉じる'),
                        ),
                    ],
                  ),
                  // フォルダは「設定」タブで選ぶが、開始できない理由はどのタブでも見えるようにする。
                  if (folderProblem != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        'ログのフォルダ: ${folderProblem.message}',
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: Theme.of(context).colorScheme.error),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Tooltip(
                        message: 'いまの記録のファイルを閉じ、この後の行は新しいファイルに書く',
                        child: OutlinedButton.icon(
                          onPressed: _m.recorder == null ? null : _m.cut,
                          icon: const Icon(Icons.content_cut),
                          label: const Text('ファイルを区切る'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      // 画面の表示だけを切り替える（記録は実名のまま）ので、監視中も使える。
                      // 文字を押しても切り替わるよう、行全体を押せるようにする。
                      Tooltip(
                        message: '画面の名前だけをジョブ表記に置き換える。記録は名前のまま書く',
                        child: InkWell(
                          borderRadius: BorderRadius.circular(20),
                          onTap: () => setState(() => _s.anonymize = !_s.anonymize),
                          child: Padding(
                            padding: const EdgeInsets.only(right: 12),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Switch(
                                  value: _s.anonymize,
                                  onChanged: (v) => setState(() => _s.anonymize = v),
                                ),
                                const SizedBox(width: 8),
                                const Text('名前を隠す'),
                              ],
                            ),
                          ),
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: _editJobs,
                        icon: const Icon(Icons.badge_outlined),
                        label: const Text('ジョブ表記'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  _RecordStatus(monitor: _m, settings: _s),
                ],
              ),
            ),
            const SizedBox(height: 8),
            const TabBar(
              tabs: [
                Tab(text: '集計'),
                Tab(text: 'ログ'),
                Tab(text: 'フィルタ'),
                Tab(text: '設定'),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: Row(
                          children: [
                            const Text('敵'),
                            const SizedBox(width: 12),
                            MultiSelectMenu(
                              allLabel: 'すべての敵',
                              unit: '体',
                              options: [
                                for (final e in enemies)
                                  (
                                    value: e.name,
                                    label: '${e.name}（${_SummaryTable._n(e.damage)}）',
                                  ),
                              ],
                              short: (n) => n,
                              searchable: true,
                              // フィルタのセットに入っている敵は、選んでいなくても上に寄せる。
                              raised: {
                                for (final set in _filterLoad?.sets ?? const <FilterSet>[])
                                  ...set.enemies,
                              },
                              selected: chosenEnemies,
                              // ログに出ていない敵（フィルタセットで選んだもの）は残す。解除ならすべて外す。
                              onChanged: (v) => setState(
                                () => _enemies = v.isEmpty
                                    ? {}
                                    : {
                                        ...v,
                                        ..._enemies.difference({for (final e in enemies) e.name}),
                                      },
                              ),
                            ),
                            const SizedBox(width: 16),
                            const Text('人'),
                            const SizedBox(width: 12),
                            MultiSelectMenu(
                              allLabel: 'すべての人',
                              unit: '人',
                              options: [
                                for (final s in scoped) (value: s.name, label: display(s.name)),
                              ],
                              selected: chosenPeople,
                              onChanged: (v) => setState(() => _people = v),
                            ),
                            if (chosenEnemies.isNotEmpty) ...[
                              const SizedBox(width: 12),
                              Flexible(
                                child: Text(
                                  '回復はどの敵にも属さないため、絞り込み中は数えない',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                            ],
                            const Spacer(),
                            TextButton.icon(
                              onPressed: summaries.isEmpty
                                  ? null
                                  : () => _copySummary(summaries, masker),
                              icon: const Icon(Icons.copy),
                              label: const Text('集計をコピー'),
                            ),
                            Tooltip(
                              message: '表示している集計表を画像にしてコピーする（名前を隠す設定を反映）',
                              child: TextButton.icon(
                                onPressed: summaries.isEmpty
                                    ? null
                                    : () => _copySummaryImage(
                                        summaries,
                                        display,
                                        title: summaryImageTitle(chosenEnemies),
                                        subtitle: summaryImageSubtitle(time, summaries.length),
                                      ),
                                icon: const Icon(Icons.image_outlined),
                                label: const Text('画像でコピー'),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: summaries.isEmpty
                            ? Center(child: Text(emptyMessage))
                            : Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Expanded(
                                    child: _SummaryTable(
                                      summaries: summaries,
                                      display: display,
                                      hidden: _s.hiddenColumns,
                                      selected: selected?.name,
                                      onSelect: (n) =>
                                          setState(() => _selected = n == _selected ? null : n),
                                    ),
                                  ),
                                  if (selected != null) ...[
                                    const VerticalDivider(width: 1),
                                    SizedBox(
                                      width: 400,
                                      child: ActorDetailPanel(
                                        summary: selected,
                                        name: display(selected.name),
                                        total: total,
                                        time: time,
                                        onClose: () => setState(() => _selected = null),
                                        onCopyText: () => _copyDetail(
                                          '${display(selected.name)}（${summaryImageTitle(chosenEnemies)}）',
                                          actorDetailSections(selected, total: total, time: time),
                                        ),
                                        onCopyImage: () => _copyDetailImage(
                                          actorDetailSections(selected, total: total, time: time),
                                          title: display(selected.name),
                                          subtitle: summaryImageTitle(chosenEnemies),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                      ),
                    ],
                  ),
                  _LogView(lines: view?.lines ?? const [], empty: emptyMessage, masker: masker),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _DirRow(
                        label: 'フィルタ',
                        icon: Icons.filter_alt_outlined,
                        hint: 'フィルタセット（*.json）を置くフォルダを選んでください',
                        path: _s.filterDir,
                        onPick: _pickFilterDir,
                      ),
                      Expanded(
                        child: FilterSetsTab(
                          folder: _s.filterDir,
                          load: _filterLoad,
                          selected: _enemies,
                          present: {for (final e in enemies) e.name},
                          onReload: _reloadFilters,
                          onToggle: _toggleSet,
                        ),
                      ),
                    ],
                  ),
                  // 横に広い窓でもスイッチと説明が離れないよう、幅を抑えて左に寄せる。
                  // スクロールは窓の幅いっぱいで受け、中身だけを左に寄せる。
                  ListView(
                    padding: const EdgeInsets.only(bottom: 16),
                    children: [
                      Align(
                        alignment: Alignment.topLeft,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 760),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // 監視中に変えると 1 回の記録が複数のファイルに分かれるため、停止中だけ変えられる。
                              if (locked)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                                  child: Card.filled(
                                    color: Theme.of(context).colorScheme.errorContainer,
                                    margin: EdgeInsets.zero,
                                    child: ListTile(
                                      leading: Icon(
                                        Icons.lock_outline,
                                        color: Theme.of(context).colorScheme.onErrorContainer,
                                      ),
                                      title: Text(
                                        '監視中は変更できません。停止してから変更してください',
                                        style: TextStyle(
                                          color: Theme.of(context).colorScheme.onErrorContainer,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              const _SectionHeader('読み込み'),
                              // フォルダの問題は、どのタブでも見える上の欄に出す。
                              _DirRow(
                                label: 'ログのフォルダ',
                                icon: Icons.folder_outlined,
                                path: _s.inputDir,
                                onPick: locked ? null : _pickInput,
                              ),
                              SwitchListTile(
                                secondary: const Icon(Icons.history),
                                title: const Text('開始時に過去のログも読む'),
                                value: _s.includePast,
                                onChanged: locked
                                    ? null
                                    : (v) => setState(() => _s.includePast = v),
                              ),
                              const Divider(),
                              const _SectionHeader('記録'),
                              _DirRow(
                                label: '出力先',
                                icon: Icons.save_alt,
                                hint: '記録を書くフォルダを選んでください',
                                path: _s.outputDir,
                                onPick: locked ? null : _pickOutput,
                              ),
                              SwitchListTile(
                                secondary: const Icon(Icons.subject),
                                title: const Text('生ログを記録する'),
                                subtitle: const Text('戦闘の行をそのまま TSV に書く。集計 CSV は後から書き出せる'),
                                value: _s.exportRaw,
                                onChanged: locked ? null : (v) => setState(() => _s.exportRaw = v),
                              ),
                              SwitchListTile(
                                secondary: const Icon(Icons.table_view_outlined),
                                title: const Text('集計 CSV も同時に書く'),
                                subtitle: const Text('オフでも、生ログを「記録を開く」で開けば書き出せる'),
                                value: _s.exportEvents,
                                onChanged: locked
                                    ? null
                                    : (v) => setState(() => _s.exportEvents = v),
                              ),
                              SwitchListTile(
                                secondary: const Icon(Icons.calendar_today_outlined),
                                title: const Text('年月日（YYYYMMDD）のフォルダに分ける'),
                                value: _s.dateFolder,
                                onChanged: locked ? null : (v) => setState(() => _s.dateFolder = v),
                              ),
                              const Divider(),
                              const _SectionHeader('集計表と画像に出す列'),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 16),
                                child: Text(
                                  '名前と与ダメージは常に出す。画像では、値がない列も省く。'
                                  '集計のコピー（表計算用）は全列のまま。監視中も変えられる',
                                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                                child: _ColumnChooser(
                                  hidden: _s.hiddenColumns,
                                  onChanged: (v) => setState(() => _s.hiddenColumns = v),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            _StatusBar(monitor: _m, loaded: _loaded, time: time),
          ],
        ),
      ),
    );
  }
}

/// [path] の CSV か生ログの TSV を読んで集計する（別の isolate で動かす）。
/// どちらかは拡張子でなく見出し行で決め、生ログなら `isRaw` を true で返す。
/// 読めなければ [FormatException] を投げる。
(RecordedLog, bool isRaw) _loadCsv(String path) {
  final log = RecordedLog();
  try {
    final content = File(path).readAsStringSync();
    final source = File(path).uri.pathSegments.last;
    final header = content.split('\n').first;
    final isRaw = header.contains('\t');
    if (isRaw) {
      log.addRawTsv(content, source: source);
    } else {
      log.addCsv(content, source: source);
    }
    return (log, isRaw);
  } on FileSystemException catch (e) {
    throw FormatException(e.message);
  }
}

/// 生ログの TSV [src] を解釈し直し、集計 CSV を [dest] に書く（別の isolate で動かす）。
/// 読めないか書けなければ [FormatException] を投げる。
void _writeEventsCsv(({String src, String dest}) p) {
  try {
    final name = eventsCsvNameFor(File(p.src).uri.pathSegments.last);
    final csv = rawTsvToCsv(
      File(p.src).readAsStringSync(),
      session: name.session,
      startedAt: name.startedAt,
    );
    File(p.dest).writeAsStringSync(csv, flush: true);
  } on FileSystemException catch (e) {
    throw FormatException(e.message);
  }
}

/// 画面に出す集計の元（監視中のウィンドウか、開いた CSV）。
typedef _View = ({
  SummaryAccumulator summary,
  Roster roster,
  Iterable<String> names,
  Iterable<({LogLine line, DateTime? observedAt})> lines,
});

class _DirRow extends StatelessWidget {
  const _DirRow({
    required this.label,
    required this.icon,
    this.hint = '未選択',
    required this.path,
    required this.onPick,
  });

  final String label;
  final IconData icon;
  final String hint;
  final String? path;

  /// null ならボタンを押せない。
  final VoidCallback? onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      leading: Icon(icon),
      title: Text(label),
      subtitle: Text(
        path ?? hint,
        overflow: TextOverflow.ellipsis,
        style: path == null ? TextStyle(color: theme.colorScheme.outline) : null,
      ),
      trailing: OutlinedButton(onPressed: onPick, child: const Text('選択…')),
    );
  }
}

/// 設定の区画の見出し。
class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        text,
        style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary),
      ),
    );
  }
}

class _SummaryTable extends StatelessWidget {
  const _SummaryTable({
    required this.summaries,
    required this.display,
    required this.hidden,
    required this.selected,
    required this.onSelect,
  });

  final List<ActorSummary> summaries;
  final String Function(String) display;

  /// 設定で隠した列の見出し。
  final Set<String> hidden;

  /// 詳細を開いている人（実名）。
  final String? selected;

  /// 行を押したとき（実名を渡す）。
  final ValueChanged<String> onSelect;

  static String _n(int v) => formatInt(v);

  @override
  Widget build(BuildContext context) {
    final total = summaries.fold<int>(0, (a, s) => a + s.damage);
    final ctx = (total: total, display: display);
    final columns = visibleSummaryColumns(hidden);
    // 数字の幅を揃え、桁が縦に並ぶようにする。
    const numStyle = TextStyle(fontFeatures: [FontFeature.tabularFigures()]);
    return SingleChildScrollView(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          columnSpacing: 20,
          showCheckboxColumn: false,
          columns: [
            for (final c in columns)
              DataColumn(
                label: c.tooltip == null
                    ? Text(c.title)
                    : Tooltip(message: c.tooltip, child: Text(c.title)),
                numeric: c.title != '名前',
              ),
          ],
          rows: [
            for (final s in summaries)
              DataRow(
                selected: s.name == selected,
                onSelectChanged: (_) => onSelect(s.name),
                cells: [
                  for (final c in columns)
                    DataCell(Text(c.cell(s, ctx), style: c.title == '名前' ? null : numStyle)),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// 集計表と画像に出す列を、分類ごとのチェックボックスで選ぶ。隠せない列は出さない。
class _ColumnChooser extends StatelessWidget {
  const _ColumnChooser({required this.hidden, required this.onChanged});

  final Set<String> hidden;
  final ValueChanged<Set<String>> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget check(String label, bool? value, ValueChanged<bool> onTap, {bool tristate = false}) =>
        InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: () => onTap(value != true),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Checkbox(value: value, tristate: tristate, onChanged: (_) => onTap(value != true)),
              Padding(padding: const EdgeInsets.only(right: 12), child: Text(label)),
            ],
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (group, titles) in summaryColumnGroups)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 分類のチェックで、その分類の列をまとめて出す・隠す。
              SizedBox(
                width: 140,
                child: check(
                  group,
                  titles.every((t) => !hidden.contains(t))
                      ? true
                      : titles.every(hidden.contains)
                      ? false
                      : null,
                  (on) => onChanged(on ? ({...hidden}..removeAll(titles)) : {...hidden, ...titles}),
                  tristate: true,
                ),
              ),
              Expanded(
                child: Wrap(
                  children: [
                    for (final t in titles)
                      check(
                        t,
                        !hidden.contains(t),
                        (on) => onChanged(on ? ({...hidden}..remove(t)) : {...hidden, t}),
                      ),
                  ],
                ),
              ),
            ],
          ),
      ],
    );
  }
}

/// 記録の状態（書いているファイル・行数・書き込みの失敗）。
class _RecordStatus extends StatelessWidget {
  const _RecordStatus({required this.monitor, required this.settings});

  final LogMonitor monitor;
  final Settings settings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = monitor.recorder;
    final String text;
    var isError = false;
    final what = [if (settings.exportRaw) '生ログ', if (settings.exportEvents) '集計 CSV'].join('と');
    if (what.isEmpty) {
      text = 'ファイルには記録しない';
    } else if (settings.outputDir == null) {
      text = '出力先が未選択のため、$whatを記録していません';
      isError = monitor.running;
    } else if (r == null) {
      text = monitor.running ? '戦闘の行が出たら$whatを記録し始めます' : '開始すると$whatを記録します';
    } else if (r.error != null) {
      text = '書き込めません（${r.pending} 行を保留中。ファイルを開いていたら閉じてください）: ${r.error}';
      isError = true;
    } else {
      final name = (r.writeLines ? r.linesFile : r.file).uri.pathSegments.last;
      final counts = [
        if (r.writeLines) '生ログ ${r.linesWritten} 行',
        if (r.writeEvents) 'CSV ${r.written} 行',
      ].join('・');
      text = '記録中: $name（$counts）';
    }
    final unsaved = monitor.unsaved;
    return Text(
      unsaved == 0 ? text : '$text／前のファイルに $unsaved 行を保留中（閉じると書きます）',
      style: theme.textTheme.bodySmall?.copyWith(
        color: isError ? theme.colorScheme.error : theme.colorScheme.outline,
      ),
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.monitor, required this.loaded, required this.time});

  final LogMonitor monitor;
  final RecordedLog? loaded;

  /// 表示している集計の戦闘時間（敵を選んでいればその敵との時間）。測れていなければ出さない。
  final Duration time;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = monitor.session;
    final l = loaded;
    final combat = [if (time > Duration.zero) '戦闘時間 ${formatDuration(time)}'];
    final parts = l != null
        ? ['記録を表示中: ${l.sources.join('、')}', '戦闘記録 ${l.eventCount} 件', ...combat]
        : <String>[
            monitor.running ? '監視中' : '停止中',
            if (s != null) ...[
              '戦闘記録 ${s.eventCount} 件',
              ...combat,
              if (s.readability != null) '読めた行 ${s.readability!.toStringAsFixed(1)}%',
              if (s.unparsedCount > 0) '読めない行 ${s.unparsedCount}',
              if (s.lastUpdated != null) '最終更新 ${_time(s.lastUpdated!)}',
            ],
          ];
    // CSV の表示中は、停止前の監視のエラーを出さない。
    final error = l == null ? monitor.error : null;
    return Material(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Text(
          error ?? parts.join('　'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: error == null ? null : theme.colorScheme.error,
          ),
        ),
      ),
    );
  }

  static String _time(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')}';
}

/// 戦闘の行をそのまま並べる（チャットなどは出さない）。新しい行が下に増え、最下部にいる間は自動で追従する。
class _LogView extends StatelessWidget {
  const _LogView({required this.lines, required this.empty, required this.masker});

  final Iterable<({LogLine line, DateTime? observedAt})> lines;

  /// 行がないときの案内。
  final String empty;
  final NameMasker? masker;

  @override
  Widget build(BuildContext context) {
    if (lines.isEmpty) return Center(child: Text(empty));
    final theme = Theme.of(context);
    final timeStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.outline,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return SelectionArea(
      child: ListView.builder(
        // 下端を起点にし、新しい行が増えても最下部に留まる。
        reverse: true,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        itemCount: lines.length,
        itemBuilder: (context, i) {
          final l = lines.elementAt(lines.length - 1 - i);
          final t = l.observedAt;
          final text = masker?.maskText(l.line.text) ?? l.line.text;
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 1),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 72,
                  child: Text(t == null ? '--:--:--' : _StatusBar._time(t), style: timeStyle),
                ),
                Expanded(child: Text(text)),
              ],
            ),
          );
        },
      ),
    );
  }
}
