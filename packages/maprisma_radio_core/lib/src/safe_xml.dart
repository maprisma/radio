/// A small, strict XML reader for programme guides (RadioDNS SPI).
///
/// No DTDs, no entity declarations, no external anything: a document with `<!DOCTYPE` or
/// `<!ENTITY` is refused before parsing ([XmlRefusedException]), only the five predefined
/// entities and numeric character references are decoded, every end tag must match, and
/// depth / node counts are capped. Mismatched or truncated input is a [FormatException].
library;

/// Thrown for documents that declare a DTD or entities (billion laughs, XXE).
class XmlRefusedException implements Exception {
  const XmlRefusedException(this.message);
  final String message;

  @override
  String toString() => 'XmlRefusedException: $message';
}

/// Deepest element nesting accepted.
const int maxXmlDepth = 64;

/// Most elements accepted in one document.
const int maxXmlElements = 60000;

/// One element: qualified [name], attributes by qualified name, child elements and the
/// concatenated direct text (character data and CDATA).
class XmlElement {
  XmlElement(this.name);

  final String name;
  final Map<String, String> attributes = {};
  final List<XmlElement> children = [];
  final StringBuffer _text = StringBuffer();

  /// Name without a namespace prefix.
  String get localName {
    final i = name.indexOf(':');
    return i < 0 ? name : name.substring(i + 1);
  }

  /// Direct text content (not including child elements).
  String get text => _text.toString();

  /// Attribute by local name (any prefix); `xml:lang` is looked up by its full name.
  String? attr(String local) {
    final direct = attributes[local];
    if (direct != null) return direct;
    for (final e in attributes.entries) {
      final i = e.key.indexOf(':');
      if (i >= 0 && e.key.substring(i + 1) == local && !e.key.startsWith('xmlns')) {
        return e.value;
      }
    }
    return null;
  }

  /// Child elements with this local name.
  Iterable<XmlElement> childrenNamed(String local) =>
      children.where((c) => c.localName == local);

  /// First child element with this local name.
  XmlElement? child(String local) {
    for (final c in children) {
      if (c.localName == local) return c;
    }
    return null;
  }
}

final RegExp _refused = RegExp(r'<!\s*(DOCTYPE|ENTITY)', caseSensitive: false);
final RegExp _nameRe = RegExp(r'[A-Za-z_:][A-Za-z0-9_:.\-]*');

/// Parses [input] into its root element.
///
/// Throws [XmlRefusedException] for DTDs/entity declarations and [FormatException] for
/// anything that is not well-formed (mismatched or unclosed tags, unknown entities, text
/// outside the root, truncation).
XmlElement parseSafeXml(String input) {
  if (_refused.hasMatch(input)) {
    throw const XmlRefusedException('DOCTYPE or ENTITY declaration');
  }
  return _XmlReader(input).parse();
}

class _XmlReader {
  _XmlReader(this.s);

  final String s;
  int i = 0;
  int _elements = 0;

  Never _fail(String what) => throw FormatException('XML: $what', s, i < s.length ? i : s.length);

  bool _startsWith(String token) => s.startsWith(token, i);

  void _skipSpace() {
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d) {
        i++;
      } else {
        break;
      }
    }
  }

  void _skipTo(String end, String what) {
    final j = s.indexOf(end, i);
    if (j < 0) _fail('unterminated $what');
    i = j + end.length;
  }

  /// Skips comments, processing instructions and white space between top-level nodes.
  void _skipMisc() {
    while (true) {
      _skipSpace();
      if (_startsWith('<?')) {
        _skipTo('?>', 'processing instruction');
      } else if (_startsWith('<!--')) {
        _skipTo('-->', 'comment');
      } else {
        return;
      }
    }
  }

  XmlElement parse() {
    if (_startsWith('﻿')) i++;
    _skipMisc();
    if (!_startsWith('<')) _fail('no root element');
    final root = _element(0);
    _skipMisc();
    if (i < s.length) _fail('content after the root element');
    return root;
  }

  String _name() {
    final m = _nameRe.matchAsPrefix(s, i);
    if (m == null) _fail('bad name');
    i = m.end;
    return m.group(0)!;
  }

  XmlElement _element(int depth) {
    if (depth >= maxXmlDepth) _fail('nesting too deep');
    if (++_elements > maxXmlElements) _fail('too many elements');
    i++; // '<'
    final el = XmlElement(_name());
    while (true) {
      _skipSpace();
      if (i >= s.length) _fail('unterminated start tag');
      if (_startsWith('/>')) {
        i += 2;
        return el;
      }
      if (_startsWith('>')) {
        i++;
        break;
      }
      final an = _name();
      _skipSpace();
      if (!_startsWith('=')) _fail('attribute without value');
      i++;
      _skipSpace();
      if (i >= s.length) _fail('unterminated attribute');
      final q = s[i];
      if (q != '"' && q != "'") _fail('unquoted attribute');
      final end = s.indexOf(q, i + 1);
      if (end < 0) _fail('unterminated attribute');
      final raw = s.substring(i + 1, end);
      if (raw.contains('<')) _fail('"<" in attribute');
      if (el.attributes.containsKey(an)) _fail('duplicate attribute');
      el.attributes[an] = _decode(raw);
      i = end + 1;
    }
    // content
    while (true) {
      if (i >= s.length) _fail('unclosed <${el.name}>');
      if (_startsWith('</')) {
        i += 2;
        final n = _name();
        if (n != el.name) _fail('mismatched </$n> for <${el.name}>');
        _skipSpace();
        if (!_startsWith('>')) _fail('bad end tag');
        i++;
        return el;
      }
      if (_startsWith('<![CDATA[')) {
        final end = s.indexOf(']]>', i + 9);
        if (end < 0) _fail('unterminated CDATA');
        el._text.write(s.substring(i + 9, end));
        i = end + 3;
        continue;
      }
      if (_startsWith('<!--')) {
        _skipTo('-->', 'comment');
        continue;
      }
      if (_startsWith('<?')) {
        _skipTo('?>', 'processing instruction');
        continue;
      }
      if (_startsWith('<!')) _fail('declaration inside content');
      if (_startsWith('<')) {
        el.children.add(_element(depth + 1));
        continue;
      }
      final next = s.indexOf('<', i);
      if (next < 0) _fail('unclosed <${el.name}>');
      el._text.write(_decode(s.substring(i, next)));
      i = next;
    }
  }

  String _decode(String raw) {
    if (!raw.contains('&')) return raw;
    final out = StringBuffer();
    var p = 0;
    while (p < raw.length) {
      final amp = raw.indexOf('&', p);
      if (amp < 0) {
        out.write(raw.substring(p));
        break;
      }
      out.write(raw.substring(p, amp));
      final semi = raw.indexOf(';', amp);
      if (semi < 0 || semi - amp > 12) _fail('bad entity reference');
      final ent = raw.substring(amp + 1, semi);
      switch (ent) {
        case 'lt':
          out.write('<');
        case 'gt':
          out.write('>');
        case 'amp':
          out.write('&');
        case 'quot':
          out.write('"');
        case 'apos':
          out.write("'");
        default:
          int? code;
          if (ent.startsWith('#x') || ent.startsWith('#X')) {
            code = int.tryParse(ent.substring(2), radix: 16);
          } else if (ent.startsWith('#')) {
            code = int.tryParse(ent.substring(1));
          }
          if (code == null || code <= 0 || code > 0x10ffff || (code >= 0xd800 && code <= 0xdfff)) {
            _fail('unknown entity &$ent;');
          }
          out.writeCharCode(code);
      }
      p = semi + 1;
    }
    return out.toString();
  }
}
