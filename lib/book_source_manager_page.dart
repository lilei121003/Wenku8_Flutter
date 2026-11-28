import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_interactions.dart';
import 'cloud_sources.dart';
import 'legado_search_page.dart';

/// A standalone page for managing custom book sources.
/// Users can add, edit, delete, import, and export custom REST API sources.
class BookSourceManagerPage extends StatefulWidget {
  const BookSourceManagerPage({super.key, required this.settings});
  final CloudSourceSettings settings;

  @override
  State<BookSourceManagerPage> createState() => _BookSourceManagerPageState();
}

class _BookSourceManagerPageState extends State<BookSourceManagerPage> {
  List<_SavedBookSource> _sources = [];
  bool _loading = true;
  File? _sourceFile;

  @override
  void initState() {
    super.initState();
    _loadSources();
  }

  Future<void> _loadSources() async {
    String? raw;
    try {
      final file = await _sourcesFile();
      if (await file.exists()) raw = await file.readAsString();
    } catch (_) {}
    raw ??= (await SharedPreferences.getInstance()).getString(
      'custom_book_sources',
    );
    if (raw != null) {
      try {
        final list = jsonDecode(raw) as List;
        final loaded = <_SavedBookSource>[];
        final keys = <String>{};
        for (final item in list) {
          if (item is! Map) continue;
          try {
            final source = _SavedBookSource.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (keys.add('${source.name}\u0000${source.url}')) {
              loaded.add(source);
            }
          } catch (_) {}
        }
        _sources = loaded;
      } catch (_) {
        _sources = [];
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _saveSources() async {
    final file = await _sourcesFile();
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode(_sources.map((e) => e.toJson()).toList()),
      flush: true,
    );
  }

  Future<File> _sourcesFile() async {
    if (_sourceFile case final file?) return file;
    final support = await getApplicationSupportDirectory();
    return _sourceFile = File(
      '${support.path}${Platform.pathSeparator}custom-book-sources-v2.json',
    );
  }

  void _addSource() {
    _openEditor(null);
  }

  void _editSource(int index) {
    _openEditor(index);
  }

  Future<void> _deleteSource(int index) async {
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('删除书源'),
        content: Text('确定删除「${_sources[index].name}」吗？'),
        actions: [
          CupertinoDialogAction(
            child: const Text('取消'),
            onPressed: () => Navigator.pop(ctx, false),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            child: const Text('删除'),
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      setState(() => _sources.removeAt(index));
      await _saveSources();
    }
  }

  Future<void> _openEditor(int? index) async {
    final source = index != null ? _sources[index] : null;
    final result = await Navigator.push<List<_SavedBookSource>>(
      context,
      CupertinoPageRoute(
        builder: (_) => _BookSourceEditorPage(source: source),
      ),
    );
    if (result != null && mounted) {
      setState(() {
        if (index != null && result.length == 1) {
          _sources[index] = result.single;
        } else {
          final keys = {
            for (final source in _sources)
              '${source.name}\u0000${source.url}',
          };
          _sources.addAll(
            result.where(
              (source) => keys.add('${source.name}\u0000${source.url}'),
            ),
          );
        }
      });
      await _saveSources();
    }
  }

  Future<void> _importFromClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (data?.text == null || data!.text!.trim().isEmpty) {
        if (mounted) showNovelFeedback(context, '剪贴板为空');
        return;
      }
      final parsed = jsonDecode(await _readSourceDocument(data.text!));
      final list = parsed is Map && parsed['bookSources'] is List
          ? parsed['bookSources'] as List
          : parsed is List
          ? parsed
          : [parsed];
      var count = 0;
      final keys = {
        for (final source in _sources) '${source.name}\u0000${source.url}',
      };
      for (final item in list) {
        if (item is Map) {
          try {
            final source = _SavedBookSource.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (!keys.add('${source.name}\u0000${source.url}')) continue;
            _sources.add(source);
            count++;
          } catch (_) {}
        }
      }
      if (count > 0) {
        await _saveSources();
        if (mounted) {
          setState(() {});
          showNovelFeedback(context, '成功导入 $count 个书源');
        }
      } else {
        if (mounted) {
          showNovelFeedback(
            context,
            _sources.isEmpty ? '未找到有效的书源数据' : '书源列表已是最新状态',
          );
        }
      }
    } catch (error) {
      if (mounted) {
        showNovelFeedback(context, '导入失败：${_sourceImportError(error)}');
      }
    }
  }

  Future<void> _exportToClipboard() async {
    if (_sources.isEmpty) {
      showNovelFeedback(context, '没有可导出的书源');
      return;
    }
    final json = jsonEncode(_sources.map((e) => e.toJson()).toList());
    await Clipboard.setData(ClipboardData(text: json));
    if (mounted) showNovelFeedback(context, '已复制 ${_sources.length} 个书源到剪贴板');
  }

  Future<void> _connectSource(_SavedBookSource source) async {
    try {
      final config = CloudSourceConfig(
        kind: CloudSourceKind.custom,
        sourceUrl: source.url,
        sourceName: source.name,
        sourceApiKey: source.apiKey,
        searchPath: source.searchPath,
        listPath: source.listPath,
        downloadPath: source.downloadPath,
        allowHttp: source.allowHttp,
        sourceRules: source.rawJson,
      );
      await widget.settings.save(CloudSourceKind.custom, config);
      if (mounted) showNovelFeedback(context, '已连接「${source.name}」');
    } catch (e) {
      if (mounted) showNovelFeedback(context, '连接失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        middle: const Text('书源管理'),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CupertinoButton(
              padding: EdgeInsets.zero,
              onPressed: () => Navigator.of(context).push(
                CupertinoPageRoute<void>(
                  builder: (_) => const LegadoSearchPage(),
                ),
              ),
              child: const Icon(CupertinoIcons.search, size: 22),
            ),
            CupertinoButton(
              padding: EdgeInsets.zero,
              child: const Icon(CupertinoIcons.arrow_down_doc, size: 22),
              onPressed: _importFromClipboard,
            ),
            CupertinoButton(
              padding: EdgeInsets.zero,
              child: const Icon(CupertinoIcons.arrow_up_doc, size: 22),
              onPressed: _exportToClipboard,
            ),
          ],
        ),
      ),
      child: SafeArea(
        child: _loading
            ? const Center(child: CupertinoActivityIndicator())
            : _sources.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          CupertinoIcons.book,
                          size: 64,
                          color: colors.onSurface.withOpacity(0.3),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          '暂无书源',
                          style: TextStyle(
                            fontSize: 16,
                            color: colors.onSurface.withOpacity(0.5),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '点击右下角 + 添加书源\n或从剪贴板导入',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            color: colors.onSurface.withOpacity(0.4),
                          ),
                        ),
                        const SizedBox(height: 24),
                        CupertinoButton.filled(
                          onPressed: _addSource,
                          child: const Text('添加书源'),
                        ),
                      ],
                    ),
                  )
                : Stack(
                    children: [
                      ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 80),
                        itemCount: _sources.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (context, index) {
                          final source = _sources[index];
                          return Container(
                            decoration: BoxDecoration(
                              color: colors.surface,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: colors.outlineVariant.withOpacity(0.3),
                              ),
                            ),
                            child: Material(
                              type: MaterialType.transparency,
                              child: ListTile(
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 4,
                                ),
                                title: Text(
                                  source.name,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  source.isLegado
                                      ? 'Legado · ${source.raw['bookSourceGroup'] ?? '未分组'} · ${source.url}'
                                      : source.url,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: colors.onSurface.withOpacity(0.5),
                                  ),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    CupertinoButton(
                                      padding: EdgeInsets.zero,
                                      child: const Icon(
                                        CupertinoIcons.link,
                                        size: 20,
                                      ),
                                      onPressed: () => _connectSource(source),
                                    ),
                                    CupertinoButton(
                                      padding: EdgeInsets.zero,
                                      child: const Icon(
                                        CupertinoIcons.pencil,
                                        size: 20,
                                      ),
                                      onPressed: () => _editSource(index),
                                    ),
                                    CupertinoButton(
                                      padding: EdgeInsets.zero,
                                      child: Icon(
                                        CupertinoIcons.delete,
                                        size: 20,
                                        color: colors.error,
                                      ),
                                      onPressed: () => _deleteSource(index),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                      Positioned(
                        right: 20,
                        bottom: 20,
                        child: FloatingActionButton(
                          onPressed: _addSource,
                          child: const Icon(Icons.add),
                        ),
                      ),
                    ],
                  ),
      ),
    );
  }
}

class _BookSourceEditorPage extends StatefulWidget {
  const _BookSourceEditorPage({this.source});
  final _SavedBookSource? source;

  @override
  State<_BookSourceEditorPage> createState() => _BookSourceEditorPageState();
}

class _BookSourceEditorPageState extends State<_BookSourceEditorPage> {
  late final _name = TextEditingController(text: widget.source?.name ?? '');
  late final _url = TextEditingController(text: widget.source?.url ?? '');
  late final _apiKey =
      TextEditingController(text: widget.source?.apiKey ?? '');
  late final _searchPath =
      TextEditingController(text: widget.source?.searchPath ?? '/search');
  late final _listPath =
      TextEditingController(text: widget.source?.listPath ?? '/list');
  late final _downloadPath =
      TextEditingController(text: widget.source?.downloadPath ?? '/download');
  late final _ruleJson = TextEditingController(
    text: widget.source?.isLegado == true
        ? const JsonEncoder.withIndent('  ').convert(widget.source!.raw)
        : '',
  );
  late bool _allowHttp = widget.source?.allowHttp ?? false;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _apiKey.dispose();
    _searchPath.dispose();
    _listPath.dispose();
    _downloadPath.dispose();
    _ruleJson.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_ruleJson.text.trim().isNotEmpty) {
      try {
        final value = jsonDecode(
          await _readSourceDocument(_ruleJson.text),
        );
        final list = value is Map && value['bookSources'] is List
            ? value['bookSources'] as List
            : value is List
            ? value
            : [value];
        final sources = <_SavedBookSource>[];
        for (final item in list) {
          if (item is! Map) continue;
          final source = _SavedBookSource.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (source.isLegado) sources.add(source);
        }
        if (sources.isEmpty) {
          showNovelFeedback(
            context,
            '缺少 bookSourceName、bookSourceUrl 或规则字段',
          );
          return;
        }
        Navigator.pop(context, sources);
      } catch (error) {
        showNovelFeedback(
          context,
          'Legado JSON 格式错误：${_sourceImportError(error)}',
        );
      }
      return;
    }
    if (_name.text.trim().isEmpty) {
      showNovelFeedback(context, '请填写书源名称');
      return;
    }
    if (_url.text.trim().isEmpty) {
      showNovelFeedback(context, '请填写 API 地址');
      return;
    }
    final uri = Uri.tryParse(_url.text.trim());
    if (uri == null || uri.host.isEmpty) {
      showNovelFeedback(context, '请填写有效的 API 地址');
      return;
    }
    Navigator.pop(context, [
      _SavedBookSource(
        name: _name.text.trim(),
        url: _url.text.trim(),
        apiKey: _apiKey.text,
        searchPath: _searchPath.text.trim(),
        listPath: _listPath.text.trim(),
        downloadPath: _downloadPath.text.trim(),
        allowHttp: _allowHttp,
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) => CupertinoPageScaffold(
        navigationBar: CupertinoNavigationBar(
          middle: Text(widget.source == null ? '添加书源' : '编辑书源'),
          trailing: CupertinoButton(
            padding: EdgeInsets.zero,
            onPressed: _save,
            child: const Text('保存'),
          ),
        ),
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Text(
                'Legado 书源 JSON 或下载 URL',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
              const SizedBox(height: 8),
              const Text(
                '可粘贴完整 JSON，也可粘贴 https:// 开头的书源文件地址。支持单个书源、书源数组和 bookSources 包裹格式。',
                style: TextStyle(fontSize: 12, height: 1.6),
              ),
              const SizedBox(height: 8),
              CupertinoTextField(
                controller: _ruleJson,
                minLines: 8,
                maxLines: 16,
                placeholder:
                    'https://example.com/sources.json\n或\n{\n  "bookSourceName": "…",\n  "bookSourceUrl": "…"\n}',
                padding: const EdgeInsets.all(12),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 20),
              if (_ruleJson.text.trim().isEmpty) ...[
                _field('书源名称', _name, '例如：笔趣阁、番茄小说…'),
                _field('API 地址', _url, 'https://api.example.com'),
                _field('API Key（可选）', _apiKey, '用于鉴权的 token'),
                const SizedBox(height: 20),
                const Text(
                  'REST API 路径配置',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
                const SizedBox(height: 8),
                _field('搜索路径', _searchPath, '/search'),
                _field('列表路径', _listPath, '/list'),
                _field('下载路径', _downloadPath, '/download'),
                const SizedBox(height: 16),
                Row(
                  children: [
                    CupertinoSwitch(
                      value: _allowHttp,
                      onChanged: (v) => setState(() => _allowHttp = v),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text(
                        '允许 HTTP（不安全）连接',
                        style: TextStyle(fontSize: 14),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      );

  Widget _field(String label, TextEditingController controller, String hint) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 6),
            CupertinoTextField(
              controller: controller,
              placeholder: hint,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            ),
          ],
        ),
      );
}

/// Serializable model for a custom book source.
class _SavedBookSource {
  const _SavedBookSource({
    required this.name,
    required this.url,
    this.apiKey = '',
    this.searchPath = '/search',
    this.listPath = '/list',
    this.downloadPath = '/download',
    this.allowHttp = false,
    this.raw = const {},
  });

  final String name, url, apiKey;
  final String searchPath, listPath, downloadPath;
  final bool allowHttp;
  final Map<String, dynamic> raw;

  bool get isLegado =>
      raw.containsKey('bookSourceUrl') ||
      raw.containsKey('bookSourceName') ||
      raw.keys.any((key) => key.startsWith('rule'));

  String get rawJson => isLegado ? jsonEncode(raw) : '';

  Map<String, dynamic> toJson() => isLegado
      ? raw
      : {
        'name': name,
        'url': url,
        'apiKey': apiKey,
        'searchPath': searchPath,
        'listPath': listPath,
        'downloadPath': downloadPath,
        'allowHttp': allowHttp,
      };

  factory _SavedBookSource.fromJson(Map<String, dynamic> json) {
    final raw = Map<String, dynamic>.from(json);
    final legado =
        raw.containsKey('bookSourceUrl') ||
        raw.containsKey('bookSourceName') ||
        raw.keys.any((key) => key.startsWith('rule'));
    final name =
        '${legado ? raw['bookSourceName'] ?? '' : raw['name'] ?? ''}'.trim();
    final url =
        '${legado ? raw['bookSourceUrl'] ?? '' : raw['url'] ?? ''}'.trim();
    if (name.isEmpty || url.isEmpty) {
      throw const FormatException('书源缺少名称或地址');
    }
    final allowHttp =
        legado
            ? Uri.tryParse(url)?.scheme == 'http'
            : raw['allowHttp'] == true;
    return _SavedBookSource(
      name: name,
      url: url,
      apiKey: legado ? '' : raw['apiKey'] ?? '',
      searchPath: legado ? '/search' : raw['searchPath'] ?? '/search',
      listPath: legado ? '/list' : raw['listPath'] ?? '/list',
      downloadPath: legado ? '/download' : raw['downloadPath'] ?? '/download',
      allowHttp: allowHttp,
      raw: raw,
    );
  }
}

Future<String> _readSourceDocument(String input) async {
  final value = input.trim();
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !{'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return value.replaceFirst('\uFEFF', '');
  }
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 12)
    ..autoUncompress = true;
  try {
    final request = await client
        .getUrl(uri)
        .timeout(const Duration(seconds: 15));
    request.followRedirects = true;
    request.maxRedirects = 5;
    request.headers
      ..set('Accept', 'application/json,text/plain;q=0.9,*/*;q=0.5')
      ..set('User-Agent', 'Wenku8-Flutter/0.5');
    final response = await request.close().timeout(
      const Duration(seconds: 25),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.listen((_) {}).cancel();
      throw FormatException('下载书源失败（HTTP ${response.statusCode}）');
    }
    final result = BytesBuilder(copy: false);
    await for (final part in response.timeout(const Duration(seconds: 25))) {
      if (result.length + part.length > 16 * 1024 * 1024) {
        throw const FormatException('书源文件超过 16 MiB');
      }
      result.add(part);
    }
    return utf8
        .decode(result.takeBytes(), allowMalformed: true)
        .replaceFirst('\uFEFF', '');
  } on SocketException {
    throw const FormatException('无法下载书源，请检查网络');
  } on TimeoutException {
    throw const FormatException('下载书源超时，请稍后重试');
  } finally {
    client.close(force: true);
  }
}

String _sourceImportError(Object error) => switch (error) {
  FormatException e when e.message.toString().isNotEmpty => e.message.toString(),
  SocketException _ => '无法下载书源，请检查网络',
  TimeoutException _ => '下载书源超时，请稍后重试',
  FileSystemException _ => '书源文件保存失败，请检查存储空间',
  _ => 'JSON 内容不是有效的 Legado 书源',
};
