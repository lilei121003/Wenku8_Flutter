import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'models.dart';

/// Read-only bridge to the source-list file used by this app.
///
/// The book-source manager owns editing and persistence. This store only
/// reloads that file for the multi-source Legado engine.
class SourceStore extends ChangeNotifier {
  static final SourceStore shared = SourceStore();

  final List<BookSource> _sources = [];
  File? _file;

  List<BookSource> get sources => List.unmodifiable(_sources);
  List<BookSource> get enabled =>
      _sources.where((source) => source.enabled).toList(growable: false);
  int get enabledCount => enabled.length;
  bool get isEmpty => _sources.isEmpty;

  BookSource? byUrl(String url) {
    for (final source in _sources) {
      if (source.bookSourceUrl == url) return source;
    }
    return null;
  }

  Future<void> load() async {
    _sources.clear();
    try {
      final support = await getApplicationSupportDirectory();
      _file = File(
        '${support.path}${Platform.pathSeparator}custom-book-sources-v2.json',
      );
      if (!await _file!.exists()) {
        notifyListeners();
        return;
      }
      final decoded = jsonDecode(await _file!.readAsString());
      if (decoded is List) {
        for (final item in BookSource.listFromJson(decoded)) {
          if (item.bookSourceUrl.isNotEmpty) _sources.add(item);
        }
      }
    } catch (_) {
      _sources.clear();
    }
    notifyListeners();
  }

  Future<void> reload() => load();
}
