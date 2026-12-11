import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

/// 跨平台 DRPY / Jsoup 风格 HTML 选择器工具（纯 Dart，Windows + Android 行为完全一致）
/// 兼容常见 DRPY 规则写法：
/// - `&&` 链式定位（如 `.module-item&&a.title&&Text`、`.pic&&img&&data-original||src`）
/// - `||` 备选规则回退
/// - `:eq(n)` / `:lt(n)` / `:gt(n)` / 逗号下标（如 `a,0`、`li,-1`）
/// - `--` 排除子元素（如 `.title--span&&Text`）
/// - 特殊属性：`Text`、`Html`、`OuterHtml` 及任意 HTML 属性
class DrpySelector {
  const DrpySelector._();

  static final RegExp _trailingIndexRe = RegExp(r'^(.+),(-?\d+)$');
  static final RegExp _eqRe = RegExp(r':eq\((-?\d+)\)$');
  static final RegExp _ltRe = RegExp(r':lt\((\d+)\)$');
  static final RegExp _gtRe = RegExp(r':gt\((\d+)\)$');
  static final RegExp _midPseudoDescendantRe =
      RegExp(r'^(.+?(?::(?:eq|lt|gt)\(-?\d+\))+)\s+(.+)$');
  static final RegExp _attrNameRe = RegExp(r'^[a-zA-Z][a-zA-Z0-9_-]*$');

  /// 解析列表，返回每个匹配节点的 `outerHtml`
  static List<String> pdfa(String html, String rule) {
    final trimmed = rule.trim();
    if (html.trim().isEmpty || trimmed.isEmpty) return const <String>[];

    final root = _parseRootElement(html);
    for (final branch in _splitTopAlternatives(trimmed)) {
      final segments = branch
          .split('&&')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (segments.isEmpty) continue;

      final matched = _selectChain(<Element>[root], segments);
      if (matched.isNotEmpty) {
        return matched.map((e) => e.outerHtml).toList();
      }
    }
    return const <String>[];
  }

  /// 解析单个文本或属性
  static String pdfh(String html, String rule) {
    final trimmed = rule.trim();
    if (html.trim().isEmpty || trimmed.isEmpty) return '';

    final root = _parseRootElement(html);
    for (final branch in _splitTopAlternatives(trimmed)) {
      final val = _evalSinglePdfh(root, branch);
      if (val.isNotEmpty) return val;
    }
    return '';
  }

  /// 解析单个链接并自动拼接为绝对 URL
  static String pd(String html, String rule, String baseUrl) {
    final raw = pdfh(html, rule);
    if (raw.isEmpty) return '';
    return urljoin(baseUrl, raw);
  }

  /// 安全拼接相对路径或协议相对 URL（`//cdn...`）
  static String urljoin(String baseUrl, String relativeUrl) {
    final rel = relativeUrl.trim();
    if (rel.isEmpty) return '';
    if (rel.startsWith('http://') || rel.startsWith('https://')) {
      return rel;
    }
    final base = baseUrl.trim();
    if (base.isEmpty) return rel;
    if (rel.startsWith('//')) {
      final scheme = Uri.tryParse(base)?.scheme ?? 'https';
      return '$scheme:$rel';
    }
    try {
      return Uri.parse(base).resolve(rel).toString();
    } catch (_) {
      return rel;
    }
  }

  static Element _parseRootElement(String html) {
    final trimmed = html.trimLeft();
    if (trimmed.toLowerCase().startsWith('<!doctype') ||
        trimmed.toLowerCase().startsWith('<html')) {
      final doc = html_parser.parse(html);
      return doc.documentElement ?? Element.tag('div');
    }
    // 片段模式包裹在容器节点中，便于根元素自身也能被选择器命中
    final doc = html_parser.parse('<html><body><div id="__drpy_root__">$html</div></body></html>');
    return doc.getElementById('__drpy_root__') ?? doc.body ?? Element.tag('div');
  }

  /// 仅拆分不在最后属性段内的顶层 `||` 备选规则（如 `.a&&Text||.b&&Text`）
  static List<String> _splitTopAlternatives(String rule) {
    if (!rule.contains('||')) return <String>[rule];
    // 若最后一段自身包含 attr1||attr2（例如 `img&&data-original||src`），不要误拆成两个分支
    final lastAmp = rule.lastIndexOf('&&');
    if (lastAmp >= 0) {
      final head = rule.substring(0, lastAmp);
      final tail = rule.substring(lastAmp + 2);
      if (!head.contains('||') && tail.contains('||')) {
        return <String>[rule];
      }
    }
    return rule.split('||').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
  }

  static String _evalSinglePdfh(Element root, String branch) {
    final segments = branch
        .split('&&')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (segments.isEmpty) return '';

    String attrSpec = 'Text';
    List<String> selectorSegments = segments;

    final last = segments.last;
    if (_looksLikeAttrSpec(last)) {
      attrSpec = last;
      selectorSegments = segments.sublist(0, segments.length - 1);
    }

    // 兼容只有属性名（如 `a&&href` 中 `a` 已匹配到根自身，或直接 `Text` / `href`）
    List<Element> targets;
    if (selectorSegments.isEmpty) {
      targets = root.children.isNotEmpty ? <Element>[root.children.first] : <Element>[root];
    } else {
      targets = _selectChain(<Element>[root], selectorSegments);
    }
    if (targets.isEmpty) return '';

    final target = targets.first;
    return _extractAttribute(target, attrSpec);
  }

  static bool _looksLikeAttrSpec(String seg) {
    final attrs = seg.split('||').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    if (attrs.isEmpty) return false;
    for (final a in attrs) {
      if (a == 'Text' || a == 'Html' || a == 'OuterHtml') continue;
      if (const <String>{
        'href',
        'src',
        'title',
        'alt',
        'style',
        'content',
        'value',
        'id',
        'class',
        'data-original',
        'data-src',
        'data-url',
        'data-href',
        'data-pic',
        'data-lazy',
        'data-lazy-src',
      }.contains(a.toLowerCase())) {
        continue;
      }
      if (a.startsWith('data-') && _attrNameRe.hasMatch(a)) continue;
      return false;
    }
    return true;
  }

  static List<Element> _selectChain(List<Element> seeds, List<String> segments) {
    var current = seeds;
    for (final rawSeg in segments) {
      final next = <Element>[];
      for (final node in current) {
        next.addAll(_querySegment(node, rawSeg));
      }
      current = next;
      if (current.isEmpty) break;
    }
    return current;
  }

  static List<Element> _querySegment(Element context, String rawSeg) {
    var seg = rawSeg.trim();
    if (seg.isEmpty) return const <Element>[];

    // 提取排除子元素语法 `--tag`
    String? excludeSelector;
    final excludeIdx = seg.indexOf('--');
    if (excludeIdx > 0) {
      excludeSelector = seg.substring(excludeIdx + 2).trim();
      seg = seg.substring(0, excludeIdx).trim();
    }

    // 兼容在后代空格选择器中嵌套 Jsoup 伪类（如 `.module-play-list:eq(1) a`）
    final midMatch = _midPseudoDescendantRe.firstMatch(seg);
    if (midMatch != null) {
      final leftSeg = midMatch.group(1)!.trim();
      final rightSeg = midMatch.group(2)!.trim();
      final parents = _querySegment(context, leftSeg);
      final collected = <Element>[];
      for (final p in parents) {
        collected.addAll(_querySegment(p, rightSeg));
      }
      if (excludeSelector != null && excludeSelector.isNotEmpty) {
        return collected.map((el) {
          final cloned = el.clone(true);
          try {
            for (final drop in cloned.querySelectorAll(excludeSelector!)) {
              drop.remove();
            }
          } catch (_) {}
          return cloned;
        }).toList();
      }
      return collected;
    }

    // 支持连续链式伪类切片（如 DRPY 模板高频写法 `li:gt(1):lt(8)`、`li:gt(0):eq(2)`）
    final filters = <({String op, int value})>[];
    while (true) {
      final eqMatch = _eqRe.firstMatch(seg);
      if (eqMatch != null) {
        final v = int.tryParse(eqMatch.group(1)!);
        if (v != null) filters.add((op: 'eq', value: v));
        seg = seg.substring(0, eqMatch.start).trim();
        continue;
      }
      final ltMatch = _ltRe.firstMatch(seg);
      if (ltMatch != null) {
        final v = int.tryParse(ltMatch.group(1)!);
        if (v != null) filters.add((op: 'lt', value: v));
        seg = seg.substring(0, ltMatch.start).trim();
        continue;
      }
      final gtMatch = _gtRe.firstMatch(seg);
      if (gtMatch != null) {
        final v = int.tryParse(gtMatch.group(1)!);
        if (v != null) filters.add((op: 'gt', value: v));
        seg = seg.substring(0, gtMatch.start).trim();
        continue;
      }
      final commaMatch = _trailingIndexRe.firstMatch(seg);
      if (commaMatch != null) {
        final v = int.tryParse(commaMatch.group(2)!);
        if (v != null) filters.add((op: 'eq', value: v));
        seg = commaMatch.group(1)!.trim();
        continue;
      }
      break;
    }

    if (seg.isEmpty) return const <Element>[];

    List<Element> found;
    try {
      if (seg == 'body' && context.localName == 'div' && context.id == '__drpy_root__') {
        found = <Element>[context];
      } else {
        found = context.querySelectorAll(seg);
        // 若片段本身根节点就是目标标签（如对 `<li>...</li>` 执行 `pdfh(item, 'li&&Text')`）
        if (found.isEmpty &&
            context.id == '__drpy_root__' &&
            context.children.length == 1 &&
            _matchesSelf(context.children.first, seg)) {
          found = <Element>[context.children.first];
        } else if (found.isEmpty && _matchesSelf(context, seg)) {
          found = <Element>[context];
        }
      }
    } catch (_) {
      return const <Element>[];
    }

    if (found.isEmpty) return const <Element>[];

    // 按原始从左到右顺序依次应用伪类切片
    for (final f in filters.reversed) {
      if (found.isEmpty) break;
      if (f.op == 'eq') {
        final idx = f.value < 0 ? found.length + f.value : f.value;
        if (idx < 0 || idx >= found.length) return const <Element>[];
        found = <Element>[found[idx]];
      } else if (f.op == 'lt') {
        found = f.value <= 0 ? const <Element>[] : found.take(f.value).toList();
      } else if (f.op == 'gt') {
        final start = f.value + 1;
        found = start >= found.length ? const <Element>[] : found.sublist(start < 0 ? 0 : start);
      }
    }

    if (excludeSelector != null && excludeSelector.isNotEmpty) {
      found = found.map((el) {
        final cloned = el.clone(true);
        try {
          for (final drop in cloned.querySelectorAll(excludeSelector!)) {
            drop.remove();
          }
        } catch (_) {}
        return cloned;
      }).toList();
    }

    return found;
  }

  static bool _matchesSelf(Element el, String selector) {
    final wrap = Element.tag('div')..append(el.clone(true));
    try {
      return wrap.querySelector(selector) != null;
    } catch (_) {
      return false;
    }
  }

  static String _extractAttribute(Element target, String attrSpec) {
    for (final attr in attrSpec.split('||').map((s) => s.trim()).where((s) => s.isNotEmpty)) {
      if (attr == 'Text') {
        final text = target.text.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (text.isNotEmpty) return text;
      } else if (attr == 'Html') {
        final inner = target.innerHtml.trim();
        if (inner.isNotEmpty) return inner;
      } else if (attr == 'OuterHtml') {
        final outer = target.outerHtml.trim();
        if (outer.isNotEmpty) return outer;
      } else {
        final v = (target.attributes[attr] ?? '').trim();
        if (v.isNotEmpty) return v;
      }
    }
    return '';
  }
}
