import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'legado_engine/models.dart';
import 'legado_engine/online_book_service.dart';
import 'legado_engine/online_repo.dart';
import 'legado_engine/source_store.dart';

class LegadoSearchPage extends StatefulWidget {
  const LegadoSearchPage({super.key});

  @override
  State<LegadoSearchPage> createState() => _LegadoSearchPageState();
}

class _LegadoSearchPageState extends State<LegadoSearchPage> {
  final _query = TextEditingController();
  final _store = SourceStore();
  OnlineRepo? _repo;
  List<SearchBook> _books = const [];
  bool _loading = false;
  int _done = 0;
  int _total = 0;
  int _failed = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSources());
  }

  Future<void> _loadSources() async {
    await _store.load();
    if (mounted) setState(() {});
  }

  Future<void> _search() async {
    final query = _query.text.trim();
    if (query.isEmpty || _loading) return;
    FocusScope.of(context).unfocus();
    _repo?.dispose();
    await _store.reload();
    final repo = OnlineRepo(store: _store, concurrency: 12);
    _repo = repo;
    setState(() {
      _loading = true;
      _books = const [];
      _done = 0;
      _total = _store.enabledCount;
      _failed = 0;
      _error = null;
    });
    try {
      await repo.searchAll(
        query,
        onSourceDone: (result) {
          if (!mounted || !identical(_repo, repo)) return;
          setState(() {
            _done++;
            if (result.ok) {
              _books = [..._books, ...result.books];
            } else {
              _failed++;
            }
          });
        },
      );
      if (mounted && identical(_repo, repo)) {
        setState(() => _loading = false);
      }
    } catch (error) {
      if (mounted && identical(_repo, repo)) {
        setState(() {
          _loading = false;
          _error = '$error';
        });
      }
    }
  }

  List<MapEntry<String, List<SearchBook>>> get _groups {
    final groups = <String, List<SearchBook>>{};
    for (final book in _books) {
      (groups[bookMergeKey(book)] ??= []).add(book);
    }
    final result = groups.entries.toList();
    result.sort((a, b) {
      final byCount = b.value.length.compareTo(a.value.length);
      if (byCount != 0) return byCount;
      return (b.value.first.name ?? '').compareTo(a.value.first.name ?? '');
    });
    return result;
  }

  @override
  void dispose() {
    _repo?.dispose();
    _store.dispose();
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CupertinoPageScaffold(
    navigationBar: const CupertinoNavigationBar(middle: Text('全源搜索')),
    child: SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: CupertinoTextField(
                    controller: _query,
                    placeholder: '书名或作者',
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _search(),
                  ),
                ),
                const SizedBox(width: 8),
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  color: CupertinoColors.activeBlue,
                  onPressed: _loading ? null : _search,
                  child: Text(_loading ? '搜索中' : '搜索'),
                ),
              ],
            ),
          ),
          if (_loading)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  LinearProgressIndicator(
                    value: _total == 0 ? null : _done / _total,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '已完成 $_done / $_total 个书源 · 失败 $_failed',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                _error!,
                style: const TextStyle(color: CupertinoColors.systemRed),
              ),
            ),
          Expanded(
            child: _groups.isEmpty
                ? Center(
                    child: Text(
                      _loading
                          ? '正在搜索全部书源…'
                          : _store.enabledCount == 0
                          ? '没有启用的书源'
                          : '还没有搜索结果',
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    itemCount: _groups.length,
                    separatorBuilder: (_, _) =>
                        const Divider(height: 1, indent: 16, endIndent: 16),
                    itemBuilder: (context, index) {
                      final group = _groups[index];
                      final book = group.value.first;
                      return ListTile(
                        title: Text(book.name ?? '未命名'),
                        subtitle: Text(
                          '${book.author ?? '未知作者'} · ${group.value.length} 个来源',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: const Icon(CupertinoIcons.chevron_right),
                        onTap: () => Navigator.of(context).push(
                          CupertinoPageRoute<void>(
                            builder: (_) => LegadoBookDetailPage(
                              book: book,
                              candidates: group.value,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    ),
  );
}

class LegadoBookDetailPage extends StatefulWidget {
  const LegadoBookDetailPage({
    super.key,
    required this.book,
    required this.candidates,
  });

  final SearchBook book;
  final List<SearchBook> candidates;

  @override
  State<LegadoBookDetailPage> createState() => _LegadoBookDetailPageState();
}

class _LegadoBookDetailPageState extends State<LegadoBookDetailPage> {
  final _store = SourceStore();
  final _service = OnlineBookService();
  late SearchBook _book = widget.book;
  OnlineBookInfo? _info;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load({SearchBook? book}) async {
    if (book != null) _book = book;
    setState(() {
      _loading = true;
      _error = null;
    });
    await _store.load();
    final source = _store.byUrl(_book.origin ?? '');
    if (source == null) {
      setState(() {
        _loading = false;
        _error = '来源书源已被删除或禁用';
      });
      return;
    }
    try {
      final info = await _service.fetchInfo(source, _book.bookUrl ?? '');
      if (!mounted) return;
      setState(() {
        _info = info;
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '$error';
        });
      }
    }
  }

  Future<void> _start() async {
    final source = _store.byUrl(_book.origin ?? '');
    final info = _info;
    if (source == null || info == null || info.chapters.isEmpty) return;
    await Navigator.of(context).push(
      CupertinoPageRoute<void>(
        builder: (_) => LegadoReaderPage(
          source: source,
          book: _book,
          info: info,
          candidates: widget.candidates,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _service.dispose();
    _store.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        middle: Text(_book.name ?? '书籍详情'),
        trailing: widget.candidates.length > 1
            ? CupertinoButton(
                padding: EdgeInsets.zero,
                onPressed: _loading ? null : _chooseSource,
                child: const Text('换源'),
              )
            : null,
      ),
      child: SafeArea(
        child: _loading
            ? const Center(child: CupertinoActivityIndicator())
            : ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  Text(
                    _book.name ?? info?.name ?? '未命名',
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(_book.author ?? info?.author ?? '未知作者'),
                  const SizedBox(height: 8),
                  Text(
                    '${_book.originName ?? '未知来源'} · ${info?.chapters.length ?? 0} 章',
                  ),
                  if (info?.kind?.trim().isNotEmpty == true) ...[
                    const SizedBox(height: 8),
                    Text(info!.kind!),
                  ],
                  if (info?.intro?.trim().isNotEmpty == true) ...[
                    const SizedBox(height: 18),
                    Text(info!.intro!),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 18),
                    Text(
                      _error!,
                      style: const TextStyle(color: CupertinoColors.systemRed),
                    ),
                  ],
                  const SizedBox(height: 24),
                  CupertinoButton.filled(
                    onPressed: info?.chapters.isNotEmpty == true ? _start : null,
                    child: const Text('开始阅读'),
                  ),
                ],
              ),
      ),
    );
  }

  Future<void> _chooseSource() async {
    final selected = await showCupertinoModalPopup<SearchBook>(
      context: context,
      builder: (_) => CupertinoActionSheet(
        title: const Text('选择来源'),
        actions: [
          for (final candidate in widget.candidates)
            CupertinoActionSheetAction(
              onPressed: () => Navigator.pop(context, candidate),
              child: Text(
                '${candidate.originName ?? '未知来源'} · ${candidate.author ?? ''}',
              ),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ),
    );
    if (selected != null) await _load(book: selected);
  }
}

class LegadoReaderPage extends StatefulWidget {
  const LegadoReaderPage({
    super.key,
    required this.source,
    required this.book,
    required this.info,
    required this.candidates,
  });

  final BookSource source;
  final SearchBook book;
  final OnlineBookInfo info;
  final List<SearchBook> candidates;

  @override
  State<LegadoReaderPage> createState() => _LegadoReaderPageState();
}

class _LegadoReaderPageState extends State<LegadoReaderPage> {
  final _service = OnlineBookService();
  late BookSource _source = widget.source;
  late SearchBook _book = widget.book;
  late OnlineBookInfo _info = widget.info;
  late int _chapter = 0;
  String _content = '';
  bool _loading = false;
  String? _error;
  double _fontSize = 19;

  @override
  void initState() {
    super.initState();
    unawaited(_loadChapter());
  }

  Future<void> _loadChapter({int? index}) async {
    if (index != null) _chapter = index.clamp(0, _info.chapters.length - 1);
    final chapter = _info.chapters[_chapter];
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final text = await _service.fetchChapterText(
        _source,
        chapter.href ?? '',
      );
      if (!mounted) return;
      setState(() {
        _content = text;
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '$error';
        });
      }
    }
  }

  Future<void> _switchSource() async {
    final selected = await showModalBottomSheet<SearchBook>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _SourceSwitchSheet(
        title: _book.name ?? '',
        author: _book.author ?? '',
        currentOrigin: _book.origin,
      ),
    );
    if (selected == null || !mounted) return;
    final store = SourceStore();
    await store.load();
    final source = store.byUrl(selected.origin ?? '');
    store.dispose();
    if (source == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final nextInfo = await _service.fetchInfo(
        source,
        selected.bookUrl ?? '',
      );
      if (nextInfo.chapters.isEmpty) throw StateError('新来源目录为空');
      final currentTitle = normalizeSearchText(_info.chapters[_chapter].title);
      var nextIndex = nextInfo.chapters.indexWhere(
        (chapter) => normalizeSearchText(chapter.title) == currentTitle,
      );
      if (nextIndex < 0) {
        nextIndex = _chapter.clamp(0, nextInfo.chapters.length - 1);
      }
      if (!mounted) return;
      setState(() {
        _source = source;
        _book = selected;
        _info = nextInfo;
        _chapter = nextIndex;
      });
      await _loadChapter();
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '换源失败：$error';
        });
      }
    }
  }

  @override
  void dispose() {
    _service.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chapter = _info.chapters[_chapter];
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        middle: Text(chapter.title, maxLines: 1),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: _loading ? null : _switchSource,
          child: const Text('换源'),
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: _loading
                  ? const Center(child: CupertinoActivityIndicator())
                  : SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(22, 18, 22, 28),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_error != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 16),
                              child: Text(
                                _error!,
                                style: const TextStyle(
                                  color: CupertinoColors.systemRed,
                                ),
                              ),
                            ),
                          SelectableText(
                            _content,
                            style: TextStyle(
                              fontSize: _fontSize,
                              height: 1.8,
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: const BoxDecoration(
                border: Border(
                  top: BorderSide(color: CupertinoColors.separator),
                ),
              ),
              child: Row(
                children: [
                  IconButton(
                    onPressed: _chapter > 0
                        ? () => _loadChapter(index: _chapter - 1)
                        : null,
                    icon: const Icon(CupertinoIcons.chevron_left),
                  ),
                  Expanded(
                    child: Column(
                      children: [
                        Text(
                          '${_chapter + 1} / ${_info.chapters.length}',
                          style: const TextStyle(fontSize: 12),
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IconButton(
                              onPressed: _fontSize > 14
                                  ? () => setState(() => _fontSize -= 1)
                                  : null,
                              icon: const Icon(CupertinoIcons.minus),
                            ),
                            IconButton(
                              onPressed: _fontSize < 30
                                  ? () => setState(() => _fontSize += 1)
                                  : null,
                              icon: const Icon(CupertinoIcons.plus),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: _chapter < _info.chapters.length - 1
                        ? () => _loadChapter(index: _chapter + 1)
                        : null,
                    icon: const Icon(CupertinoIcons.chevron_right),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SourceSwitchSheet extends StatefulWidget {
  const _SourceSwitchSheet({
    required this.title,
    required this.author,
    this.currentOrigin,
  });

  final String title;
  final String author;
  final String? currentOrigin;

  @override
  State<_SourceSwitchSheet> createState() => _SourceSwitchSheetState();
}

class _SourceSwitchSheetState extends State<_SourceSwitchSheet> {
  final _store = SourceStore();
  OnlineRepo? _repo;
  List<SearchBook> _candidates = const [];
  bool _loading = true;
  int _done = 0;
  int _total = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_search());
  }

  Future<void> _search() async {
    await _store.load();
    final repo = OnlineRepo(store: _store);
    _repo = repo;
    setState(() => _total = _store.enabledCount);
    await repo.searchAll(
      widget.title,
      onSourceDone: (result) {
        if (!mounted || !identical(_repo, repo) || !result.ok) return;
        final title = normalizeSearchText(widget.title);
        final author = normalizeSearchText(widget.author);
        final added = result.books.where((book) {
          final name = normalizeSearchText(book.name);
          return (name == title || name.contains(title)) &&
              (author.isEmpty ||
                  normalizeSearchText(book.author) == author);
        });
        setState(() {
          _done++;
          final keys = {
            for (final item in _candidates)
              '${item.origin}\u0000${item.bookUrl}',
          };
          _candidates = [
            ..._candidates,
            ...added.where(
              (item) => keys.add('${item.origin}\u0000${item.bookUrl}'),
            ),
          ];
        });
      },
    );
    if (mounted) setState(() => _loading = false);
  }

  @override
  void dispose() {
    _repo?.dispose();
    _store.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SizedBox(
      height: MediaQuery.sizeOf(context).height * .72,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '换源 · ${widget.title}',
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                CupertinoButton(
                  padding: EdgeInsets.zero,
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
              ],
            ),
          ),
          if (_loading)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                children: [
                  LinearProgressIndicator(
                    value: _total == 0 ? null : _done / _total,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '正在检查 $_done / $_total 个书源',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          Expanded(
            child: _candidates.isEmpty
                ? Center(
                    child: Text(_loading ? '正在寻找可换来源…' : '没有找到匹配来源'),
                  )
                : ListView.builder(
                    itemCount: _candidates.length,
                    itemBuilder: (context, index) {
                      final candidate = _candidates[index];
                      return ListTile(
                        title: Text(candidate.originName ?? '未知来源'),
                        subtitle: Text(candidate.author ?? ''),
                        trailing: candidate.origin == widget.currentOrigin
                            ? const Text('当前')
                            : const Icon(CupertinoIcons.chevron_right),
                        onTap: () => Navigator.pop(context, candidate),
                      );
                    },
                  ),
          ),
        ],
      ),
    ),
  );
}

String normalizeSearchText(String? value) => (value ?? '')
    .trim()
    .replaceAll(RegExp(r'[\s\u3000]+'), '')
    .toLowerCase();
