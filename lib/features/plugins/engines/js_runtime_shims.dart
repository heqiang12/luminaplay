import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import 'drpy_muban.dart';

/// 完整版跨平台 JS 运行期垫片（兼容 DRPY2 社区规则 + CatVodOpen 猫影视 JS 规则）
/// 提供：
/// - 完整 `CryptoJS`（MD5 / SHA1 / SHA256 / HmacSHA256 / AES CBC&ECB + Pkcs7/Zero/NoPadding + Utf8/Base64/Hex/Latin1）
/// - DRPY2 全局常量与工具（`MOBILE_UA` / `PC_UA` / `$js.toString` / `jsp` / `pdfl` / `withHeaders` / `setItem`/`getItem`）
/// - CatVodOpen 标准运行时（`req` / `load` 轻量 cheerio DOM 选择器 / `_` lodash 常用方法）
class JsRuntimeShims {
  const JsRuntimeShims._();

  /// 构建完整的 QuickJS 宿主初始化脚本
  static String buildHostPrelude() {
    return '''
var MOBILE_UA = 'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';
var PC_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';
var UC_UA = 'Mozilla/5.0 (Linux; U; Android 13; zh-CN; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/100.0.4896.58 UCBrowser/15.5.2.1235 Mobile Safari/537.36';
var IOS_UA = 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1';
var UA = PC_UA;

var __lp_logs = [];
function log(msg) { try { __lp_logs.push(typeof msg === 'string' ? msg : JSON.stringify(msg)); } catch (e) {} }
function print(msg) { log(msg); }
var console = { log: log, warn: log, error: log, info: log, debug: log };

// DRPY2 v2 常用语法糖：lazy: \$js.toString(() => { ... })
var \$js = {
  toString: function(fn) {
    if (typeof fn === 'string') return fn.indexOf('js:') === 0 ? fn : ('js:' + fn);
    if (typeof fn !== 'function') return '';
    var src = fn.toString().trim();
    var firstBrace = src.indexOf('{');
    var lastBrace = src.lastIndexOf('}');
    if (firstBrace >= 0 && lastBrace > firstBrace) {
      return 'js:' + src.slice(firstBrace + 1, lastBrace).trim();
    }
    return 'js:' + src;
  }
};

var rule_fetch_params = { headers: { 'User-Agent': MOBILE_UA }, timeout: 10000, encoding: 'utf-8' };
var fetch_params = rule_fetch_params;

function __hostHttp(url, opts) {
  return sendMessage('__lp_http', JSON.stringify({ url: String(url || ''), opts: opts || {} }));
}
function __hostHttpFull(url, opts) {
  return sendMessage('__lp_http_full', JSON.stringify({ url: String(url || ''), opts: opts || {} }));
}
function request(url, opts) { return __hostHttp(url, opts); }
function fetch(url, opts) { return __hostHttp(url, opts); }
function getHtml(url, opts) { return __hostHttp(url, opts); }
function getCode(url, opts) { return __hostHttp(url, opts); }
function post(url, opts) { return __hostHttp(url, Object.assign({ method: 'POST' }, opts || {})); }
function fetchCookie(url, opts) {
  return __hostHttpFull(url, Object.assign({ withHeaders: true }, opts || {})).then(function(r) {
    try {
      var parsed = typeof r === 'string' ? JSON.parse(r) : r;
      return (parsed && parsed.cookie) ? parsed.cookie : '';
    } catch (e) { return ''; }
  });
}

// CatVodOpen 标准异步 HTTP 客户端：返回 { content, headers, code }
async function req(url, opts) {
  var raw = await __hostHttpFull(url, opts || {});
  try {
    var parsed = typeof raw === 'string' ? JSON.parse(raw) : raw;
    return {
      code: parsed.code || 200,
      headers: parsed.headers || {},
      content: parsed.body || ''
    };
  } catch (e) {
    return { code: 200, headers: {}, content: String(raw || '') };
  }
}

function pdfa(html, rule) {
  return sendMessage('__lp_pdfa', JSON.stringify({ html: String(html || ''), rule: String(rule || '') }));
}
function pdfh(html, rule) {
  return sendMessage('__lp_pdfh', JSON.stringify({ html: String(html || ''), rule: String(rule || '') }));
}
function pd(html, rule, baseUrl) {
  var fallbackBase = typeof HOST !== 'undefined' ? HOST : (typeof MY_URL !== 'undefined' ? MY_URL : '');
  return sendMessage('__lp_pd', JSON.stringify({
    html: String(html || ''),
    rule: String(rule || ''),
    baseUrl: String(baseUrl || fallbackBase || '')
  }));
}
function pdfl(html, listRule, attrRule, baseUrl) {
  var items = pdfa(html, listRule) || [];
  var out = [];
  for (var i = 0; i < items.length; i++) {
    out.push(baseUrl ? pd(items[i], attrRule, baseUrl) : pdfh(items[i], attrRule));
  }
  return out;
}
function urljoin(base, rel) {
  return sendMessage('__lp_urljoin', JSON.stringify({ base: String(base || ''), rel: String(rel || '') }));
}
function urljoin2(base, rel) { return urljoin(base, rel); }

var jsp = {
  pdfa: pdfa,
  pdfh: pdfh,
  pd: pd,
  pdfl: pdfl,
  pjfa: function(html, rule) {
    try {
      var obj = typeof html === 'string' ? JSON.parse(html) : html;
      var parts = String(rule || '').split('.');
      for (var i = 0; i < parts.length; i++) {
        if (!parts[i]) continue;
        obj = obj ? obj[parts[i]] : null;
      }
      return Array.isArray(obj) ? obj : [];
    } catch (e) { return []; }
  },
  pjfh: function(html, rule) {
    try {
      var obj = typeof html === 'string' ? JSON.parse(html) : html;
      var parts = String(rule || '').split('.');
      for (var i = 0; i < parts.length; i++) {
        if (!parts[i]) continue;
        obj = obj ? obj[parts[i]] : null;
      }
      return obj == null ? '' : String(obj);
    } catch (e) { return ''; }
  }
};

function base64Encode(s) {
  return sendMessage('__lp_b64enc', JSON.stringify({ s: String(s || '') }));
}
function base64Decode(s) {
  return sendMessage('__lp_b64dec', JSON.stringify({ s: String(s || '') }));
}
function btoa(s) { return base64Encode(s); }
function atob(s) { return base64Decode(s); }
function urlencode(s) { return encodeURIComponent(String(s || '')); }
function urldecode(s) { try { return decodeURIComponent(String(s || '')); } catch (e) { return String(s || ''); } }
function md5(s) { return sendMessage('__lp_md5', JSON.stringify({ s: String(s || '') })); }
function md5X(s) { return md5(s); }
function sha1(s) { return sendMessage('__lp_hash', JSON.stringify({ alg: 'sha1', s: String(s || '') })); }
function sha256(s) { return sendMessage('__lp_hash', JSON.stringify({ alg: 'sha256', s: String(s || '') })); }

// 规则级 KV 持久化缓存
function setItem(k, v) { return sendMessage('__lp_kv', JSON.stringify({ op: 'set', k: String(k || ''), v: String(v || '') })); }
function getItem(k, def) {
  var v = sendMessage('__lp_kv', JSON.stringify({ op: 'get', k: String(k || '') }));
  return (v === null || v === undefined || v === '') ? (def !== undefined ? def : '') : v;
}
function clearItem(k) { return sendMessage('__lp_kv', JSON.stringify({ op: 'del', k: String(k || '') })); }

// ===================== 完整 CryptoJS 兼容层 =====================
function __WordArray(base64Str) {
  this._b64 = String(base64Str || '');
}
__WordArray.prototype.toString = function(encoder) {
  if (!encoder || encoder === CryptoJS.enc.Hex) {
    return sendMessage('__lp_enc', JSON.stringify({ op: 'b64_to_hex', s: this._b64 }));
  }
  if (encoder === CryptoJS.enc.Base64) {
    return this._b64;
  }
  if (encoder === CryptoJS.enc.Utf8 || encoder === CryptoJS.enc.Latin1) {
    return base64Decode(this._b64);
  }
  return this._b64;
};

var CryptoJS = {
  enc: {
    Utf8: {
      parse: function(s) { return new __WordArray(base64Encode(String(s || ''))); },
      stringify: function(wa) { return wa instanceof __WordArray ? base64Decode(wa._b64) : String(wa || ''); }
    },
    Latin1: {
      parse: function(s) { return new __WordArray(base64Encode(String(s || ''))); },
      stringify: function(wa) { return wa instanceof __WordArray ? base64Decode(wa._b64) : String(wa || ''); }
    },
    Base64: {
      parse: function(s) { return new __WordArray(String(s || '')); },
      stringify: function(wa) { return wa instanceof __WordArray ? wa._b64 : String(wa || ''); }
    },
    Hex: {
      parse: function(s) { return new __WordArray(sendMessage('__lp_enc', JSON.stringify({ op: 'hex_to_b64', s: String(s || '') }))); },
      stringify: function(wa) { return wa instanceof __WordArray ? sendMessage('__lp_enc', JSON.stringify({ op: 'b64_to_hex', s: wa._b64 })) : String(wa || ''); }
    }
  },
  mode: { CBC: 'CBC', ECB: 'ECB' },
  pad: { Pkcs7: 'Pkcs7', ZeroPadding: 'ZeroPadding', NoPadding: 'NoPadding' },
  MD5: function(s) {
    var txt = s instanceof __WordArray ? base64Decode(s._b64) : String(s || '');
    return CryptoJS.enc.Hex.parse(md5(txt));
  },
  SHA1: function(s) {
    var txt = s instanceof __WordArray ? base64Decode(s._b64) : String(s || '');
    return CryptoJS.enc.Hex.parse(sha1(txt));
  },
  SHA256: function(s) {
    var txt = s instanceof __WordArray ? base64Decode(s._b64) : String(s || '');
    return CryptoJS.enc.Hex.parse(sha256(txt));
  },
  HmacSHA256: function(msg, key) {
    var mTxt = msg instanceof __WordArray ? base64Decode(msg._b64) : String(msg || '');
    var kTxt = key instanceof __WordArray ? base64Decode(key._b64) : String(key || '');
    var hex = sendMessage('__lp_hash', JSON.stringify({ alg: 'hmac_sha256', s: mTxt, key: kTxt }));
    return CryptoJS.enc.Hex.parse(hex);
  },
  AES: {
    encrypt: function(message, key, cfg) {
      cfg = cfg || {};
      var dataB64 = message instanceof __WordArray ? message._b64 : base64Encode(String(message || ''));
      var keyB64 = key instanceof __WordArray ? key._b64 : base64Encode(String(key || ''));
      var ivB64 = cfg.iv ? (cfg.iv instanceof __WordArray ? cfg.iv._b64 : base64Encode(String(cfg.iv))) : '';
      var outB64 = sendMessage('__lp_aes', JSON.stringify({
        op: 'encrypt',
        data: dataB64,
        key: keyB64,
        iv: ivB64,
        mode: cfg.mode || 'CBC',
        padding: cfg.padding || 'Pkcs7'
      }));
      var wa = new __WordArray(outB64);
      return {
        ciphertext: wa,
        toString: function(fmt) {
          if (fmt === CryptoJS.enc.Hex) return wa.toString(CryptoJS.enc.Hex);
          return outB64;
        }
      };
    },
    decrypt: function(cipher, key, cfg) {
      cfg = cfg || {};
      var dataB64;
      if (cipher && typeof cipher === 'object' && cipher.ciphertext instanceof __WordArray) {
        dataB64 = cipher.ciphertext._b64;
      } else if (cipher instanceof __WordArray) {
        dataB64 = cipher._b64;
      } else {
        dataB64 = String(cipher || '');
      }
      var keyB64 = key instanceof __WordArray ? key._b64 : base64Encode(String(key || ''));
      var ivB64 = cfg.iv ? (cfg.iv instanceof __WordArray ? cfg.iv._b64 : base64Encode(String(cfg.iv))) : '';
      var outB64 = sendMessage('__lp_aes', JSON.stringify({
        op: 'decrypt',
        data: dataB64,
        key: keyB64,
        iv: ivB64,
        mode: cfg.mode || 'CBC',
        padding: cfg.padding || 'Pkcs7'
      }));
      return new __WordArray(outB64);
    }
  }
};
var Crypto = CryptoJS;

// ===================== 轻量 cheerio / load(html) DOM 兼容层（供 CatVodOpen 使用） =====================
function __CheerioSelection(nodes) {
  this._nodes = Array.isArray(nodes) ? nodes : [];
  this.length = this._nodes.length;
  for (var i = 0; i < this._nodes.length; i++) {
    this[i] = this._nodes[i];
  }
}
__CheerioSelection.prototype.find = function(sel) {
  var collected = [];
  for (var i = 0; i < this._nodes.length; i++) {
    var htmlStr = (this._nodes[i] && this._nodes[i].outerHtml) ? this._nodes[i].outerHtml : String(this._nodes[i] || '');
    var matched = sendMessage('__lp_dom_query', JSON.stringify({ html: htmlStr, selector: String(sel || '') })) || [];
    for (var j = 0; j < matched.length; j++) collected.push(matched[j]);
  }
  return new __CheerioSelection(collected);
};
__CheerioSelection.prototype.attr = function(name) {
  if (!this._nodes.length) return '';
  var attrs = this._nodes[0].attrs || {};
  return attrs[name] !== undefined ? String(attrs[name]) : '';
};
__CheerioSelection.prototype.text = function() {
  var out = [];
  for (var i = 0; i < this._nodes.length; i++) {
    out.push(this._nodes[i].text || '');
  }
  return out.join('');
};
__CheerioSelection.prototype.html = function() {
  return this._nodes.length ? (this._nodes[0].innerHtml || '') : '';
};
__CheerioSelection.prototype.eq = function(idx) {
  var realIdx = idx < 0 ? this._nodes.length + idx : idx;
  if (realIdx < 0 || realIdx >= this._nodes.length) return new __CheerioSelection([]);
  return new __CheerioSelection([this._nodes[realIdx]]);
};
__CheerioSelection.prototype.first = function() { return this.eq(0); };
__CheerioSelection.prototype.last = function() { return this.eq(this._nodes.length - 1); };
__CheerioSelection.prototype.each = function(fn) {
  for (var i = 0; i < this._nodes.length; i++) {
    if (fn.call(this._nodes[i], i, this._nodes[i]) === false) break;
  }
  return this;
};
__CheerioSelection.prototype.map = function(fn) {
  var out = [];
  for (var i = 0; i < this._nodes.length; i++) {
    out.push(fn.call(this._nodes[i], i, this._nodes[i]));
  }
  return { get: function() { return out; }, toArray: function() { return out; } };
};
__CheerioSelection.prototype.toArray = function() { return this._nodes.slice(); };

function load(html) {
  var rootHtml = String(html || '');
  var \$ = function(sel) {
    if (sel instanceof __CheerioSelection) return sel;
    if (sel && typeof sel === 'object' && typeof sel.outerHtml === 'string') {
      return new __CheerioSelection([sel]);
    }
    var matched = sendMessage('__lp_dom_query', JSON.stringify({ html: rootHtml, selector: String(sel || '') })) || [];
    return new __CheerioSelection(matched);
  };
  \$.html = function() { return rootHtml; };
  return \$;
}
var cheerio = { load: load };

// ===================== 常用 lodash 子集（供 CatVodOpen 使用） =====================
var _ = {
  isEmpty: function(v) {
    if (v == null) return true;
    if (typeof v === 'string' || Array.isArray(v)) return v.length === 0;
    if (typeof v === 'object') return Object.keys(v).length === 0;
    return false;
  },
  isArray: Array.isArray,
  isString: function(v) { return typeof v === 'string'; },
  isObject: function(v) { return v !== null && typeof v === 'object'; },
  each: function(col, fn) {
    if (Array.isArray(col)) {
      for (var i = 0; i < col.length; i++) { if (fn(col[i], i) === false) break; }
    } else if (col && typeof col === 'object') {
      var ks = Object.keys(col);
      for (var j = 0; j < ks.length; j++) { if (fn(col[ks[j]], ks[j]) === false) break; }
    }
  },
  map: function(col, fn) {
    if (!Array.isArray(col)) return [];
    var out = [];
    for (var i = 0; i < col.length; i++) out.push(fn(col[i], i));
    return out;
  },
  filter: function(col, fn) { return Array.isArray(col) ? col.filter(fn) : []; },
  find: function(col, fn) { return Array.isArray(col) ? col.find(fn) : undefined; },
  uniq: function(arr) {
    if (!Array.isArray(arr)) return [];
    var s = [];
    for (var i = 0; i < arr.length; i++) { if (s.indexOf(arr[i]) === -1) s.push(arr[i]); }
    return s;
  },
  trim: function(s) { return String(s || '').trim(); },
  startsWith: function(s, t) { return String(s || '').indexOf(String(t || '')) === 0; },
  endsWith: function(s, t) { var a = String(s || ''), b = String(t || ''); return a.slice(a.length - b.length) === b; },
  join: function(arr, sep) { return Array.isArray(arr) ? arr.join(sep == null ? ',' : sep) : ''; },
  split: function(s, sep) { return String(s || '').split(sep); }
};

var __lp_result = undefined;
function setResult(v) { __lp_result = v; return v; }
function setResult2(v) { __lp_result = v; return v; }

${DrpyMubanRegistry.jsMubanScript}
''';
  }

  /// Dart 侧 DOM 查询桥接实现（供 JS `cheerio` / `load(html)` 调用）
  static List<Map<String, dynamic>> queryDomNodes(String html, String selector) {
    final trimmedSel = selector.trim();
    if (html.trim().isEmpty || trimmedSel.isEmpty) {
      return const <Map<String, dynamic>>[];
    }
    try {
      final isFullDoc = html.trimLeft().toLowerCase().startsWith('<!doctype') ||
          html.trimLeft().toLowerCase().startsWith('<html');
      final doc = isFullDoc
          ? html_parser.parse(html)
          : html_parser.parse('<html><body><div id="__cheerio_root__">$html</div></body></html>');
      final root = isFullDoc
          ? (doc.documentElement ?? doc.body ?? Element.tag('div'))
          : (doc.getElementById('__cheerio_root__') ?? doc.body ?? Element.tag('div'));

      var elements = root.querySelectorAll(trimmedSel);
      // 兼容直接对单元素片段选择其自身标签
      if (elements.isEmpty && !isFullDoc && root.children.length == 1) {
        final wrap = Element.tag('div')..append(root.children.first.clone(true));
        if (wrap.querySelector(trimmedSel) != null) {
          elements = <Element>[root.children.first];
        }
      }

      return elements.map((el) {
        final attrs = <String, String>{};
        el.attributes.forEach((k, v) {
          attrs[k.toString()] = v;
        });
        return <String, dynamic>{
          'tag': el.localName ?? '',
          'text': el.text.replaceAll(RegExp(r'\s+'), ' ').trim(),
          'innerHtml': el.innerHtml,
          'outerHtml': el.outerHtml,
          'attrs': attrs,
        };
      }).toList();
    } catch (_) {
      return const <Map<String, dynamic>>[];
    }
  }

  /// 将 CatVodOpen ES Module 脚本（含 `import ... from 'assets://...'` 与 `export default { ... }`）
  /// 安全转写为 QuickJS 沙箱可直接执行的通用绑定代码
  static String normalizeCatVodModuleScript(String rawScript) {
    var code = rawScript;

    // 1. 移除 CatVodOpen 常见的内置资产 import（宿主垫片已全局注入 load/Crypto/CryptoJS/_）
    code = code.replaceAll(
      RegExp(
        r'''^\s*import\s+[\s\S]*?\s+from\s+['"](?:assets://|cat://|\./lib/|../lib/|crypto-js|cheerio|lodash)[^'"]*['"]\s*;?\s*$''',
        multiLine: true,
      ),
      '',
    );

    // 2. 将 `export function __jsEvalReturn()` 或 `export default { ... }` 绑定到 `var __catvod_module = ...`
    code = code.replaceAll(
      RegExp(r'\bexport\s+default\s+'),
      'var __catvod_module = ',
    );
    code = code.replaceAll(
      RegExp(r'\bexport\s+function\s+'),
      'function ',
    );
    code = code.replaceAll(
      RegExp(r'\bexport\s+async\s+function\s+'),
      'async function ',
    );

    return code;
  }
}
