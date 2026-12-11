import 'dart:convert';
import 'dart:typed_data';

/// 纯 Dart 实现的标准 FIPS-197 AES-128 / AES-192 / AES-256 块加密器
/// 支持 CBC / ECB 模式与 PKCS7 / ZeroPadding / NoPadding，供 QuickJS 内 `CryptoJS.AES` 桥接调用。
class AesCipher {
  const AesCipher._();

  static const List<int> _sBox = <int>[
    0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
    0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
    0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
    0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
    0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
    0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
    0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
    0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
    0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
    0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
    0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
    0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
    0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
    0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
    0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
    0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
  ];

  static const List<int> _invSBox = <int>[
    0x52, 0x09, 0x6a, 0xd5, 0x30, 0x36, 0xa5, 0x38, 0xbf, 0x40, 0xa3, 0x9e, 0x81, 0xf3, 0xd7, 0xfb,
    0x7c, 0xe3, 0x39, 0x82, 0x9b, 0x2f, 0xff, 0x87, 0x34, 0x8e, 0x43, 0x44, 0xc4, 0xde, 0xe9, 0xcb,
    0x54, 0x7b, 0x94, 0x32, 0xa6, 0xc2, 0x23, 0x3d, 0xee, 0x4c, 0x95, 0x0b, 0x42, 0xfa, 0xc3, 0x4e,
    0x08, 0x2e, 0xa1, 0x66, 0x28, 0xd9, 0x24, 0xb2, 0x76, 0x5b, 0xa2, 0x49, 0x6d, 0x8b, 0xd1, 0x25,
    0x72, 0xf8, 0xf6, 0x64, 0x86, 0x68, 0x98, 0x16, 0xd4, 0xa4, 0x5c, 0xcc, 0x5d, 0x65, 0xb6, 0x92,
    0x6c, 0x70, 0x48, 0x50, 0xfd, 0xed, 0xb9, 0xda, 0x5e, 0x15, 0x46, 0x57, 0xa7, 0x8d, 0x9d, 0x84,
    0x90, 0xd8, 0xab, 0x00, 0x8c, 0xbc, 0xd3, 0x0a, 0xf7, 0xe4, 0x58, 0x05, 0xb8, 0xb3, 0x45, 0x06,
    0xd0, 0x2c, 0x1e, 0x8f, 0xca, 0x3f, 0x0f, 0x02, 0xc1, 0xaf, 0xbd, 0x03, 0x01, 0x13, 0x8a, 0x6b,
    0x3a, 0x91, 0x11, 0x41, 0x4f, 0x67, 0xdc, 0xea, 0x97, 0xf2, 0xcf, 0xce, 0xf0, 0xb4, 0xe6, 0x73,
    0x96, 0xac, 0x74, 0x22, 0xe7, 0xad, 0x35, 0x85, 0xe2, 0xf9, 0x37, 0xe8, 0x1c, 0x75, 0xdf, 0x6e,
    0x47, 0xf1, 0x1a, 0x71, 0x1d, 0x29, 0xc5, 0x89, 0x6f, 0xb7, 0x62, 0x0e, 0xaa, 0x18, 0xbe, 0x1b,
    0xfc, 0x56, 0x3e, 0x4b, 0xc6, 0xd2, 0x79, 0x20, 0x9a, 0xdb, 0xc0, 0xfe, 0x78, 0xcd, 0x5a, 0xf4,
    0x1f, 0xdd, 0xa8, 0x33, 0x88, 0x07, 0xc7, 0x31, 0xb1, 0x12, 0x10, 0x59, 0x27, 0x80, 0xec, 0x5f,
    0x60, 0x51, 0x7f, 0xa9, 0x19, 0xb5, 0x4a, 0x0d, 0x2d, 0xe5, 0x7a, 0x9f, 0x93, 0xc9, 0x9c, 0xef,
    0xa0, 0xe0, 0x3b, 0x4d, 0xae, 0x2a, 0xf5, 0xb0, 0xc8, 0xeb, 0xbb, 0x3c, 0x83, 0x53, 0x99, 0x61,
    0x17, 0x2b, 0x04, 0x7e, 0xba, 0x77, 0xd6, 0x26, 0xe1, 0x69, 0x14, 0x63, 0x55, 0x21, 0x0c, 0x7d,
  ];

  static const List<int> _rCon = <int>[
    0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36,
  ];

  /// 加密字节数组，返回密文字节
  static Uint8List encryptBytes({
    required Uint8List plaintext,
    required Uint8List key,
    Uint8List? iv,
    String mode = 'CBC',
    String padding = 'Pkcs7',
  }) {
    final normKey = _normalizeKey(key);
    final roundKeys = _expandKey(normKey);
    final rounds = (normKey.length ~/ 4) + 6;
    final padded = _pad(plaintext, padding);

    final out = Uint8List(padded.length);
    final isCbc = mode.toUpperCase() != 'ECB';
    final prev = Uint8List(16);
    if (isCbc && iv != null) {
      for (var i = 0; i < 16 && i < iv.length; i++) {
        prev[i] = iv[i];
      }
    }

    for (var offset = 0; offset < padded.length; offset += 16) {
      final block = Uint8List(16);
      for (var i = 0; i < 16; i++) {
        block[i] = isCbc ? (padded[offset + i] ^ prev[i]) : padded[offset + i];
      }
      final enc = _encryptBlock(block, roundKeys, rounds);
      out.setRange(offset, offset + 16, enc);
      if (isCbc) {
        prev.setAll(0, enc);
      }
    }
    return out;
  }

  /// 解密字节数组，返回明文字节
  static Uint8List decryptBytes({
    required Uint8List ciphertext,
    required Uint8List key,
    Uint8List? iv,
    String mode = 'CBC',
    String padding = 'Pkcs7',
  }) {
    if (ciphertext.isEmpty) return Uint8List(0);
    final usableLen = ciphertext.length - (ciphertext.length % 16);
    if (usableLen == 0) return Uint8List(0);

    final normKey = _normalizeKey(key);
    final roundKeys = _expandKey(normKey);
    final rounds = (normKey.length ~/ 4) + 6;

    final out = Uint8List(usableLen);
    final isCbc = mode.toUpperCase() != 'ECB';
    final prev = Uint8List(16);
    if (isCbc && iv != null) {
      for (var i = 0; i < 16 && i < iv.length; i++) {
        prev[i] = iv[i];
      }
    }

    for (var offset = 0; offset < usableLen; offset += 16) {
      final block = Uint8List.sublistView(ciphertext, offset, offset + 16);
      final dec = _decryptBlock(block, roundKeys, rounds);
      for (var i = 0; i < 16; i++) {
        out[offset + i] = isCbc ? (dec[i] ^ prev[i]) : dec[i];
      }
      if (isCbc) {
        prev.setRange(0, 16, block);
      }
    }
    return _unpad(out, padding);
  }

  /// 将十六进制字符串解析为字节数组
  static Uint8List hexToBytes(String hex) {
    final cleaned = hex.replaceAll(RegExp(r'\s+'), '');
    final len = cleaned.length ~/ 2;
    final out = Uint8List(len);
    for (var i = 0; i < len; i++) {
      out[i] = int.parse(cleaned.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  /// 将字节数组编码为小写十六进制字符串
  static String bytesToHex(Uint8List bytes) {
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  /// 便捷 Base64 输入输出接口（直接对接 JS 桥接）
  static String encryptBase64({
    required String dataBase64,
    required String keyBase64,
    String? ivBase64,
    String mode = 'CBC',
    String padding = 'Pkcs7',
  }) {
    final enc = encryptBytes(
      plaintext: Uint8List.fromList(base64Decode(dataBase64)),
      key: Uint8List.fromList(base64Decode(keyBase64)),
      iv: (ivBase64 != null && ivBase64.isNotEmpty)
          ? Uint8List.fromList(base64Decode(ivBase64))
          : null,
      mode: mode,
      padding: padding,
    );
    return base64Encode(enc);
  }

  static String decryptBase64({
    required String dataBase64,
    required String keyBase64,
    String? ivBase64,
    String mode = 'CBC',
    String padding = 'Pkcs7',
  }) {
    final dec = decryptBytes(
      ciphertext: Uint8List.fromList(base64Decode(dataBase64)),
      key: Uint8List.fromList(base64Decode(keyBase64)),
      iv: (ivBase64 != null && ivBase64.isNotEmpty)
          ? Uint8List.fromList(base64Decode(ivBase64))
          : null,
      mode: mode,
      padding: padding,
    );
    return base64Encode(dec);
  }

  /// 将任意长度 Key 规整为合法 AES 密钥长度（16 / 24 / 32 字节）
  static Uint8List _normalizeKey(Uint8List key) {
    if (key.length == 16 || key.length == 24 || key.length == 32) {
      return key;
    }
    final target = key.length < 16 ? 16 : (key.length < 24 ? 24 : 32);
    final out = Uint8List(target);
    final copyLen = key.length < target ? key.length : target;
    out.setRange(0, copyLen, key);
    return out;
  }

  static Uint8List _pad(Uint8List data, String padding) {
    final p = padding.toLowerCase();
    if (p == 'nopadding' || p == 'none') {
      final rem = data.length % 16;
      if (rem == 0) return data;
      final out = Uint8List(data.length + (16 - rem));
      out.setAll(0, data);
      return out;
    }
    if (p == 'zeropadding' || p == 'zero') {
      final rem = data.length % 16;
      if (rem == 0 && data.isNotEmpty) return data;
      final out = Uint8List(data.length + (16 - rem));
      out.setAll(0, data);
      return out;
    }
    // 默认 PKCS7 / PKCS5
    final padLen = 16 - (data.length % 16);
    final out = Uint8List(data.length + padLen);
    out.setAll(0, data);
    for (var i = data.length; i < out.length; i++) {
      out[i] = padLen;
    }
    return out;
  }

  static Uint8List _unpad(Uint8List data, String padding) {
    if (data.isEmpty) return data;
    final p = padding.toLowerCase();
    if (p == 'nopadding' || p == 'none') {
      return data;
    }
    if (p == 'zeropadding' || p == 'zero') {
      var end = data.length;
      while (end > 0 && data[end - 1] == 0) {
        end--;
      }
      return Uint8List.sublistView(data, 0, end);
    }
    // 默认 PKCS7
    final padLen = data.last;
    if (padLen < 1 || padLen > 16 || padLen > data.length) {
      return data;
    }
    for (var i = data.length - padLen; i < data.length; i++) {
      if (data[i] != padLen) return data;
    }
    return Uint8List.sublistView(data, 0, data.length - padLen);
  }

  static Uint8List _expandKey(Uint8List key) {
    final nk = key.length ~/ 4;
    final nr = nk + 6;
    final totalWords = 4 * (nr + 1);
    final w = Uint8List(totalWords * 4);
    w.setAll(0, key);

    final temp = Uint8List(4);
    var i = nk;
    while (i < totalWords) {
      final prevOffset = (i - 1) * 4;
      temp[0] = w[prevOffset];
      temp[1] = w[prevOffset + 1];
      temp[2] = w[prevOffset + 2];
      temp[3] = w[prevOffset + 3];

      if (i % nk == 0) {
        final t0 = temp[0];
        temp[0] = _sBox[temp[1]] ^ _rCon[i ~/ nk];
        temp[1] = _sBox[temp[2]];
        temp[2] = _sBox[temp[3]];
        temp[3] = _sBox[t0];
      } else if (nk > 6 && i % nk == 4) {
        temp[0] = _sBox[temp[0]];
        temp[1] = _sBox[temp[1]];
        temp[2] = _sBox[temp[2]];
        temp[3] = _sBox[temp[3]];
      }

      final curOffset = i * 4;
      final nkOffset = (i - nk) * 4;
      for (var j = 0; j < 4; j++) {
        w[curOffset + j] = w[nkOffset + j] ^ temp[j];
      }
      i++;
    }
    return w;
  }

  static Uint8List _encryptBlock(Uint8List input, Uint8List roundKeys, int nr) {
    final s = Uint8List.fromList(input);
    _addRoundKey(s, roundKeys, 0);

    for (var round = 1; round < nr; round++) {
      for (var i = 0; i < 16; i++) {
        s[i] = _sBox[s[i]];
      }
      _shiftRows(s);
      _mixColumns(s);
      _addRoundKey(s, roundKeys, round * 16);
    }

    for (var i = 0; i < 16; i++) {
      s[i] = _sBox[s[i]];
    }
    _shiftRows(s);
    _addRoundKey(s, roundKeys, nr * 16);
    return s;
  }

  static Uint8List _decryptBlock(Uint8List input, Uint8List roundKeys, int nr) {
    final s = Uint8List.fromList(input);
    _addRoundKey(s, roundKeys, nr * 16);

    for (var round = nr - 1; round >= 1; round--) {
      _invShiftRows(s);
      for (var i = 0; i < 16; i++) {
        s[i] = _invSBox[s[i]];
      }
      _addRoundKey(s, roundKeys, round * 16);
      _invMixColumns(s);
    }

    _invShiftRows(s);
    for (var i = 0; i < 16; i++) {
      s[i] = _invSBox[s[i]];
    }
    _addRoundKey(s, roundKeys, 0);
    return s;
  }

  static void _addRoundKey(Uint8List s, Uint8List rk, int offset) {
    for (var i = 0; i < 16; i++) {
      s[i] ^= rk[offset + i];
    }
  }

  static void _shiftRows(Uint8List s) {
    // Row 1: left shift 1
    var t = s[1];
    s[1] = s[5];
    s[5] = s[9];
    s[9] = s[13];
    s[13] = t;
    // Row 2: left shift 2
    t = s[2];
    s[2] = s[10];
    s[10] = t;
    t = s[6];
    s[6] = s[14];
    s[14] = t;
    // Row 3: left shift 3
    t = s[15];
    s[15] = s[11];
    s[11] = s[7];
    s[7] = s[3];
    s[3] = t;
  }

  static void _invShiftRows(Uint8List s) {
    // Row 1: right shift 1
    var t = s[13];
    s[13] = s[9];
    s[9] = s[5];
    s[5] = s[1];
    s[1] = t;
    // Row 2: right shift 2
    t = s[2];
    s[2] = s[10];
    s[10] = t;
    t = s[6];
    s[6] = s[14];
    s[14] = t;
    // Row 3: right shift 3
    t = s[3];
    s[3] = s[7];
    s[7] = s[11];
    s[11] = s[15];
    s[15] = t;
  }

  static int _xtime(int a) => ((a << 1) ^ (((a >> 7) & 1) * 0x1b)) & 0xff;

  static int _mul(int a, int b) {
    var res = 0;
    var aa = a;
    var bb = b;
    for (var i = 0; i < 8; i++) {
      if ((bb & 1) != 0) res ^= aa;
      aa = _xtime(aa);
      bb >>= 1;
    }
    return res;
  }

  static void _mixColumns(Uint8List s) {
    for (var c = 0; c < 4; c++) {
      final i = c * 4;
      final a0 = s[i];
      final a1 = s[i + 1];
      final a2 = s[i + 2];
      final a3 = s[i + 3];
      s[i] = _mul(a0, 2) ^ _mul(a1, 3) ^ a2 ^ a3;
      s[i + 1] = a0 ^ _mul(a1, 2) ^ _mul(a2, 3) ^ a3;
      s[i + 2] = a0 ^ a1 ^ _mul(a2, 2) ^ _mul(a3, 3);
      s[i + 3] = _mul(a0, 3) ^ a1 ^ a2 ^ _mul(a3, 2);
    }
  }

  static void _invMixColumns(Uint8List s) {
    for (var c = 0; c < 4; c++) {
      final i = c * 4;
      final a0 = s[i];
      final a1 = s[i + 1];
      final a2 = s[i + 2];
      final a3 = s[i + 3];
      s[i] = _mul(a0, 0x0e) ^ _mul(a1, 0x0b) ^ _mul(a2, 0x0d) ^ _mul(a3, 0x09);
      s[i + 1] = _mul(a0, 0x09) ^ _mul(a1, 0x0e) ^ _mul(a2, 0x0b) ^ _mul(a3, 0x0d);
      s[i + 2] = _mul(a0, 0x0d) ^ _mul(a1, 0x09) ^ _mul(a2, 0x0e) ^ _mul(a3, 0x0b);
      s[i + 3] = _mul(a0, 0x0b) ^ _mul(a1, 0x0d) ^ _mul(a2, 0x09) ^ _mul(a3, 0x0e);
    }
  }
}
