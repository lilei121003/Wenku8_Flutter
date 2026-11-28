import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

/// A public-format Legado / 阅读 App book source.
///
/// This is an independent JSON adapter. It keeps the original document intact
/// so users can export it without losing fields this app does not consume yet.
class LegadoBookSource {
  LegadoBookSource(this.raw);

  final Map<String, dynamic> raw;

  static LegadoBookSource? tryParse(Object? value) {
    if (value is! Map) return null;
    final map = Map<String, dynamic>.from(value);
    if (!map.containsKey('bookSourceUrl') &&
        !map.containsKey('bookSourceName') &&
        map['ruleSearch'] is! Map) {
      return null;
    }
    final source = LegadoBookSource(map);
    return source.name.isNotEmpty && source.url.isNotEmpty ? source : null;
  }

  String get name => '${raw['bookSourceName'] ?? ''}'.trim();
  String get url => '${raw['bookSourceUrl'] ?? ''}'.trim();
  String get group => '${raw['bookSourceGroup'] ?? ''}'.trim();
  String get searchUrl => '${raw['searchUrl'] ?? ''}'.trim();
  String get exploreUrl => '${raw['exploreUrl'] ?? ''}'.trim();
  bool get enabled => raw['enabled'] != false;
  bool get allowsHttp => Uri.tryParse(url)?.scheme == 'http';

  Map<String, dynamic> get searchRules => _rules('ruleSearch');
  Map<String, dynamic> get exploreRules => _rules('ruleExplore');
  Map<String, dynamic> get bookInfoRules => _rules('ruleBookInfo');
  Map<String, dynamic> get tocRules => _rules('ruleToc');
  Map<String, dynamic> get contentRules => _rules('ruleContent');

  String rule(Map<String, dynamic> rules, String key) {
    final value = rules[key];
    return value == null ? '' : '$value'.trim();
  }

  Map<String, dynamic> _rules(String key) {
    final value = raw[key];
    if (value is Map) return Map<String, dynamic>.from(value);
    if (value is String && value.trim().startsWith('{')) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    return const {};
  }

  Map<String, String> get requestHeaders {
    final result = <String, String>{
      'User-Agent':
          'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) '
          'AppleWebKit/605.1.15 Mobile/15E148',
      'Accept':
          'text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8',
    };
    dynamic value = raw['header'];
    if (value is String && value.trim().isNotEmpty) {
      try {
        value = jsonDecode(value);
      } catch (_) {}
    }
    if (value is Map) {
      for (final entry in value.entries) {
        final header = '${entry.value}'.trim();
        if (header.isNotEmpty && !header.contains('\r') && !header.contains('\n')) {
          result['${entry.key}'] = header;
        }
      }
    }
    return result;
  }

  List<({String name, String url})> get exploreCategories {
    final result = <({String name, String url})>[];
    for (final line in exploreUrl.split(RegExp(r'[\r\n]+'))) {
      final value = line.trim();
      if (value.isEmpty) continue;
      final split = value.indexOf('::');
      final name = split < 0 ? '发现' : value.substring(0, split).trim();
      final url = split < 0 ? value : value.substring(split + 2).trim();
      if (name.isNotEmpty && url.isNotEmpty) {
        result.add((name: name, url: url));
      }
    }
    return result;
  }

  static String expandTemplate(
    String template,
    Map<String, String> variables,
  ) {
    var value = template
        .replaceAll('{{source.key}}', variables['key'] ?? '')
        .replaceAll('{{source.page}}', variables['page'] ?? '1')
        .replaceAll('{{baseUrl}}', variables['baseUrl'] ?? '')
        .replaceAll('{{bookSourceUrl}}', variables['baseUrl'] ?? '');
    for (final entry in variables.entries) {
      value = value.replaceAll(
        '{{${entry.key}}}',
        entry.key == 'page' ? entry.value : Uri.encodeComponent(entry.value),
      );
    }
    return value;
  }
}

class LegadoNode {
  const LegadoNode({this.element, this.value});

  final Element? element;
  final dynamic value;
}

/// A decoded search, discover, details, table-of-contents or chapter page.
class LegadoPage {
  LegadoPage._({
    required this.text,
    required this.url,
    required this.document,
    required this.json,
  });

  final String text;
  final Uri url;
  final Document? document;
  final dynamic json;

  factory LegadoPage.parse({
    required String text,
    required Uri url,
    String contentType = '',
  }) {
    dynamic decoded;
    final trimmed = text.trimLeft();
    if (contentType.toLowerCase().contains('json') ||
        trimmed.startsWith('{') ||
        trimmed.startsWith('[')) {
      try {
        decoded = jsonDecode(text);
      } catch (_) {}
    }
    return LegadoPage._(
      text: text,
      url: url,
      document: decoded == null ? html_parser.parse(text, sourceUrl: '$url') : null,
      json: decoded,
    );
  }

  List<LegadoNode> nodes(String rule) {
    for (final candidate in _fallbacks(rule)) {
      final clean = _withoutTransforms(candidate);
      if (clean.isEmpty) continue;
      if (_isJsonRule(clean) && json != null) {
        final values = _jsonPath(json, clean);
        if (values.isNotEmpty) {
          return [
            for (final value in values)
              if (value is Map || value is String || value is num || value is bool)
                LegadoNode(value: value),
          ];
        }
        continue;
      }
      if (document != null) {
        final values = _selectElements(
          _SelectionRoot.document(document!),
          clean,
        );
        if (values.isNotEmpty) {
          return [for (final value in values) LegadoNode(element: value)];
        }
      }
    }
    return const [];
  }

  String? valueOf(
    LegadoNode node,
    String rule, {
    bool joinAll = false,
  }) {
    for (final candidate in _fallbacks(rule)) {
      final transformed = _withoutTransforms(candidate);
      if (transformed.isEmpty) continue;
      String? value;
      if (_isJsonRule(transformed) && node.value != null) {
        final values = _jsonPath(node.value, transformed);
        value = values.isEmpty
            ? null
            : values.map(_stringValue).where((e) => e.isNotEmpty).join('\n');
      } else if (node.element != null) {
        value = _valueFromElement(node.element!, transformed, joinAll: joinAll);
      } else {
        value = _stringValue(node.value);
      }
      value = _applyTransforms(value, candidate);
      if (value != null && value.trim().isNotEmpty) return value.trim();
    }
    return null;
  }

  String? pageValue(String rule, {bool joinAll = true}) {
    final matches = nodes(rule);
    if (matches.isEmpty) {
      if (_isJsonRule(_withoutTransforms(rule)) && json != null) {
        final values = _jsonPath(json, _withoutTransforms(rule));
        final value = values.map(_stringValue).where((e) => e.isNotEmpty).join('\n');
        return _applyTransforms(value, rule)?.trim();
      }
      return null;
    }
    if (matches.length == 1) {
      return valueOf(matches.first, '@text', joinAll: joinAll);
    }
    return matches
        .map((node) => valueOf(node, '@text', joinAll: joinAll) ?? '')
        .where((value) => value.isNotEmpty)
        .join('\n');
  }

  Uri? resolve(String? raw, {Uri? from}) {
    final value = raw?.trim();
    if (value == null || value.isEmpty) return null;
    try {
      final parsed = Uri.parse(value);
      if (parsed.hasScheme) return parsed;
      return (from ?? url).resolve(value);
    } catch (_) {
      return null;
    }
  }

  String? _valueFromElement(
    Element start,
    String rule, {
    required bool joinAll,
  }) {
    final parts = rule
        .split('@')
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList();
    if (parts.isEmpty) return start.text;
    final terminal = _isTerminal(parts.last) ? parts.removeLast() : '';
    final elements = _selectFromElement(start, parts);
    if (elements.isEmpty) return null;
    final selected = joinAll ? elements : elements.take(1).toList();
    final values = selected
        .map((element) => _extractElement(element, terminal))
        .whereType<String>()
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty);
    return values.join(joinAll ? '\n' : '');
  }

  static List<Element> _selectFromElement(
    Element start,
    List<String> selectors,
  ) {
    if (selectors.isEmpty) return [start];
    var current = <Element>[start];
    for (final selector in selectors) {
      final css = _normalizeSelector(selector);
      if (css.isEmpty) continue;
      final next = <Element>[];
      for (final element in current) {
        next.addAll(element.querySelectorAll(css));
      }
      current = _applyIndex(next, selector);
      if (current.isEmpty) break;
    }
    return current;
  }

  static List<Element> _selectElements(
    _SelectionRoot root,
    String rule,
  ) {
    final parts = rule
        .split('@')
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList();
    if (parts.isNotEmpty && _isTerminal(parts.last)) parts.removeLast();
    if (parts.isEmpty) return const [];
    final first = _normalizeSelector(parts.first);
    var current = root.querySelectorAll(first);
    current = _applyIndex(current, parts.first);
    for (final selector in parts.skip(1)) {
      final css = _normalizeSelector(selector);
      if (css.isEmpty) continue;
      final next = <Element>[];
      for (final element in current) {
        next.addAll(element.querySelectorAll(css));
      }
      current = _applyIndex(next, selector);
    }
    return current;
  }

  static List<Element> _applyIndex(List<Element> values, String selector) {
    final match = RegExp(r'!(-?\d+)$').firstMatch(selector);
    if (match == null) return values;
    final raw = int.tryParse(match.group(1) ?? '');
    if (raw == null || values.isEmpty) return values;
    final index = raw < 0 ? values.length + raw : raw;
    return index >= 0 && index < values.length ? [values[index]] : const [];
  }

  static String _normalizeSelector(String raw) {
    var value = raw.trim();
    value = value.replaceFirst(RegExp(r'^@?css:'), '');
    value = value.replaceFirst(RegExp(r'^(-?\d+)$'), r':nth-child($1)');
    value = value.replaceAllMapped(
      RegExp(r'(^|[\s>+~])tag[.]'),
      (match) => '${match.group(1)}',
    );
    value = value.replaceAllMapped(
      RegExp(r'(^|[\s>+~])class[.]'),
      (match) => '${match.group(1)}.',
    );
    value = value.replaceAllMapped(
      RegExp(r'(^|[\s>+~])id[.]'),
      (match) => '${match.group(1)}#',
    );
    return value.replaceFirst(RegExp(r'!-?\d+$'), '');
  }

  static String? _extractElement(Element element, String terminal) {
    switch (terminal) {
      case '':
      case 'text':
      case 'innerText':
        return element.text;
      case 'ownText':
        return element.nodes.whereType<Text>().map((node) => node.text).join();
      case 'html':
      case 'outerHtml':
        return element.outerHtml;
      case 'all':
        return element.text;
    }
    final attribute = terminal.startsWith('attr:')
        ? terminal.substring(5)
        : terminal.startsWith('data-')
        ? terminal
        : terminal;
    return element.attributes[attribute] ??
        element.attributes[attribute.toLowerCase()];
  }

  static bool _isTerminal(String value) => {
    'text',
    'innerText',
    'ownText',
    'html',
    'outerHtml',
    'all',
    'href',
    'src',
    'content',
    'value',
    'title',
    'alt',
  }.contains(value) ||
      value.startsWith('attr:') ||
      value.startsWith('data-');

  static bool _isJsonRule(String rule) {
    final value = rule.replaceFirst(RegExp(r'^@?json:'), '').trim();
    return value.startsWith(r'$') ||
        value.startsWith('[') ||
        value.startsWith('.');
  }

  static List<String> _fallbacks(String rule) =>
      rule.split('||').map((value) => value.trim()).where((e) => e.isNotEmpty).toList();

  static String _withoutTransforms(String rule) {
    final index = rule.indexOf('##');
    return (index < 0 ? rule : rule.substring(0, index)).trim();
  }

  static String? _applyTransforms(String? input, String rule) {
    if (input == null) return null;
    final parts = rule.split('##');
    if (parts.length < 2) return input;
    var value = input;
    for (var index = 1; index + 1 < parts.length; index += 2) {
      try {
        value = value.replaceAll(RegExp(parts[index]), parts[index + 1]);
      } catch (_) {}
    }
    return value;
  }

  static List<dynamic> _jsonPath(dynamic root, String raw) {
    var path = raw.replaceFirst(RegExp(r'^@?json:'), '').trim();
    if (path.isEmpty) return [root];
    if (!path.startsWith(r'$')) path = '$path';
    var values = <dynamic>[root];
    final token = RegExp(
      r'''[.]([A-Za-z0-9_\-\u4e00-\u9fff]+)|\[(?:'([^']*)'|"([^"]*)"|(\d+)|[*])\]''',
    );
    for (final match in token.allMatches(path.substring(1))) {
      final key = match.group(1) ?? match.group(2) ?? match.group(3);
      final index = match.group(4);
      final wildcard = match.group(0) == '[*]';
      final next = <dynamic>[];
      for (final value in values) {
        if (wildcard && value is List) {
          next.addAll(value);
        } else if (key != null && value is Map) {
          if (value.containsKey(key)) next.add(value[key]);
        } else if (key != null && value is List) {
          for (final item in value) {
            if (item is Map && item.containsKey(key)) next.add(item[key]);
          }
        } else if (index != null && value is List) {
          final offset = int.tryParse(index);
          if (offset != null && offset >= 0 && offset < value.length) {
            next.add(value[offset]);
          }
        }
      }
      values = next;
    }
    return values;
  }

  static String _stringValue(dynamic value) => switch (value) {
    null => '',
    Map() || List() => jsonEncode(value),
    _ => '$value',
  };
}

abstract class _SelectionRoot {
  factory _SelectionRoot.document(Document value) = _DocumentSelectionRoot;
  List<Element> querySelectorAll(String selector);
}

class _DocumentSelectionRoot implements _SelectionRoot {
  const _DocumentSelectionRoot(this.document);
  final Document document;
  @override
  List<Element> querySelectorAll(String selector) =>
      document.querySelectorAll(selector);
}
