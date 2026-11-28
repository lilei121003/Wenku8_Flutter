import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart' show Color;

import 'catalog.dart';
import 'legado_engine/models.dart';
import 'legado_engine/online_book_service.dart';
import 'legado_engine/online_repo.dart';
import 'legado_engine/source_store.dart';

class LegadoBookRef {
  LegadoBookRef({
    required this.id,
    required this.book,
    required this.source,
    required this.candidates,
    required this.novel,
  });

  final int id;
  SearchBook book;
  BookSource source;
  List<SearchBook> candidates;
  Novel novel;
  OnlineBookInfo? info;
}

/// Aggregates each enabled Legado source's first website recommendation
/// category for the app's discovery feed.
class LegadoAggregateRepository extends NovelRepository {
  LegadoAggregateRepository({
    SourceStore? store,
    OnlineBookService? service,
    int concurrency = 12,
  }) : store = store ?? SourceStore.shared,
       service = service ?? OnlineBookService() {
    online = OnlineRepo(store: this.store, concurrency: concurrency);
  }

  final SourceStore store;
  final OnlineBookService service;
  late final OnlineRepo online;
  final Map<int, LegadoBookRef> _refs = {};
  bool _loaded = false;

  LegadoBookRef? refFor(int id) => _refs[id];
  void dispose() {
    online.dispose();
    service.dispose();
  }

  Future<void> _ensureSources() async {
    if (_loaded) {
      await store.reload();
      return;
    }
    await store.load();
    _loaded = true;
  }

  Future<List<List<SearchBook>>> _recommendationGroups({int page = 1}) async {
    await _ensureSources();
    const pageSize = 24;
    final results = await online.exploreFirstOfEach(
      page: page,
      maxSources: pageSize,
      sourceOffset: (page - 1) * pageSize,
    );
    final groups = <String, List<SearchBook>>{};
    for (final result in results) {
      for (final book in result.books) {
        (groups[bookMergeKey(book)] ??= []).add(book);
      }
    }
    final merged = groups.values.toList();
    merged.sort((a, b) => b.length.compareTo(a.length));
    return merged;
  }

  @override
  Future<List<Novel>> list() async => (await browse()).items;

  @override
  Future<NovelPage> browse({
    NovelSort sort = NovelSort.lastUpdate,
    int page = 1,
    bool refresh = false,
  }) async {
    final groups = await _recommendationGroups(page: page);
    final totalSources = online.exploreCapableSources().length;
    final results = <Novel>[];
    for (final group in groups) {
      if (group.isEmpty) continue;
      final book = group.first;
      final id = _idFor(book);
      final source = store.byUrl(book.origin ?? '');
      if (source == null) continue;
      final novel = _novelFor(id, book);
      _refs[id] = LegadoBookRef(
        id: id,
        book: book,
        source: source,
        candidates: group,
        novel: novel,
      );
      results.add(novel);
    }
    return NovelPage(
      items: List.unmodifiable(results),
      page: page,
      totalPages: totalSources == 0
          ? 1
          : (totalSources / 24).ceil(),
    );
  }

  @override
  Future<List<Novel>> search(String query) async {
    await _ensureSources();
    final results = await online.searchAll(query);
    final groups = <String, List<SearchBook>>{};
    for (final result in results) {
      for (final book in result.books) {
        (groups[bookMergeKey(book)] ??= []).add(book);
      }
    }
    final novels = <Novel>[];
    for (final group in groups.values) {
      if (group.isEmpty) continue;
      final book = group.first;
      final source = store.byUrl(book.origin ?? '');
      if (source == null) continue;
      final id = _idFor(book);
      final novel = _novelFor(id, book);
      _refs[id] = LegadoBookRef(
        id: id,
        book: book,
        source: source,
        candidates: group,
        novel: novel,
      );
      novels.add(novel);
    }
    novels.sort((a, b) {
      final ba = bookRelevanceScore(_refs[a.id]!.book, query);
      final bb = bookRelevanceScore(_refs[b.id]!.book, query);
      return bb.compareTo(ba);
    });
    return novels;
  }

  @override
  Future<Novel?> find(int id) async => _refs[id]?.novel;

  @override
  Future<Novel> detail(Novel novel) async {
    final ref = _refs[novel.id];
    if (ref == null) return novel;
    final info = await service.fetchInfo(ref.source, ref.book.bookUrl ?? '');
    ref.info = info;
    final updated = Novel(
      id: novel.id,
      title: info.name?.trim().isNotEmpty == true ? info.name! : novel.title,
      author:
          info.author?.trim().isNotEmpty == true ? info.author! : novel.author,
      genre: info.kind?.trim().isNotEmpty == true ? info.kind! : novel.genre,
      summary:
          info.intro?.trim().isNotEmpty == true ? info.intro! : novel.summary,
      colors: novel.colors,
      isComplete: novel.isComplete,
      coverUrl: info.coverUrl ?? novel.coverUrl,
      lastUpdate: info.updateTime ?? novel.lastUpdate,
      chapterCount: info.chapters.length,
    );
    ref.novel = updated;
    return updated;
  }

  @override
  Future<List<NovelChapter>> chapters(int id) async {
    final ref = _refs[id];
    if (ref == null) return const [];
    final info =
        ref.info ??= await service.fetchInfo(ref.source, ref.book.bookUrl ?? '');
    return List.unmodifiable([
      for (final (index, chapter) in info.chapters.indexed)
        NovelChapter(chapter.title, '', id: index + 1),
    ]);
  }

  @override
  Future<String> chapterContent(int novelId, NovelChapter chapter) async {
    final ref = _refs[novelId];
    if (ref == null || chapter.id <= 0) {
      throw const FormatException('书源记录已失效');
    }
    final info =
        ref.info ??= await service.fetchInfo(ref.source, ref.book.bookUrl ?? '');
    if (chapter.id > info.chapters.length) {
      throw const FormatException('章节不存在');
    }
    return service.fetchChapterText(
      ref.source,
      info.chapters[chapter.id - 1].href ?? '',
    );
  }

  Novel _novelFor(int id, SearchBook book) => Novel(
    id: id,
    title: book.name?.trim().isNotEmpty == true ? book.name! : '未命名书籍',
    author: book.author?.trim().isNotEmpty == true ? book.author! : '未知作者',
    genre: book.kind?.trim().isNotEmpty == true ? book.kind! : '书源推荐',
    summary: book.intro?.trim().isNotEmpty == true
        ? book.intro!
        : '来自 ${book.originName ?? '书源'} 的推荐书籍。',
    colors: const [Color(0xFF527D86), Color(0xFF263F49)],
    coverUrl: book.coverUrl,
    lastUpdate: book.time,
    chapterCount: 0,
  );

  int _idFor(SearchBook book) {
    final bytes = sha1
        .convert(utf8.encode('${book.origin}\u0000${book.bookUrl}'))
        .bytes;
    final value =
        ((bytes[0] << 24) |
            (bytes[1] << 16) |
            (bytes[2] << 8) |
            bytes[3]) &
        0x1fffffff;
    return 0x40000000 | value;
  }
}
