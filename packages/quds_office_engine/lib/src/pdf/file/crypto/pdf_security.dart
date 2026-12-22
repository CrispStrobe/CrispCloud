import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../../crypto/aes.dart';
import '../cos/pdf_cos.dart';
import '../cos/pdf_open_error.dart';
import 'pdf_password_prep.dart';
import 'pdf_rc4.dart';

/// Printing allowed by the opened PDF's standard security permissions.
enum PdfPrintQuality {
  /// The document forbids printing.
  denied,

  /// Printing may reproduce only a low-resolution page image.
  lowResolution,

  /// Printing may preserve the original page content at full fidelity.
  full,
}

/// ISO 32000-1 §7.6 Standard security handler (Rev 2–4, plus Rev 5/6 AES-256).
class PdfSecurity {
  /// PdfSecurity API.
  PdfSecurity._({
    required this.revision,
    required this.key,
    required this.permissions,
    required this.encryptMetadata,
    required this.aes,
    required this.filter,
    this._cryptFilters,
  });

  /// revision API.
  final int revision;

  /// File encryption key.
  final Uint8List key;

  /// /P permission bits.
  final int permissions;

  /// encryptMetadata API.
  final bool encryptMetadata;

  /// True when strings/streams use AES (Rev 4+).
  final bool aes;

  /// Security handler name.
  final String filter;

  final _Aes256CryptFilters? _cryptFilters;

  /// canPrint API.
  bool get canPrint => permissions & 4 != 0;

  /// Whether printing at full fidelity is permitted.
  bool get canPrintHighQuality =>
      canPrint && (revision < 3 || permissions & (1 << 11) != 0);

  /// The print permission as a single mutually exclusive value.
  PdfPrintQuality get printQuality {
    if (!canPrint) return PdfPrintQuality.denied;
    return canPrintHighQuality
        ? PdfPrintQuality.full
        : PdfPrintQuality.lowResolution;
  }

  /// canModify API.
  bool get canModify => permissions & 8 != 0;

  /// canCopy API.
  bool get canCopy => permissions & 16 != 0;

  /// canAnnotate API.
  bool get canAnnotate => permissions & 32 != 0;

  /// None when the trailer has no /Encrypt.
  static PdfSecurity? open(
    PdfCosDict encrypt,
    PdfCos? id0, {
    String? password,
  }) {
    final String filter = pdfCosName(encrypt['Filter']) ?? '';
    if (filter.isNotEmpty && filter != 'Standard') {
      throw const PdfOpenException(PdfOpenError.unsupportedHandler);
    }
    final int rev = pdfCosInt(encrypt['R']) ?? 2;
    if (rev == 5 || rev == 6) {
      return _openAes256(encrypt, revision: rev, password: password);
    }
    if (rev < 2 || rev > 6) {
      throw const PdfOpenException(PdfOpenError.unsupportedHandler);
    }
    if (password == null) {
      try {
        return _openLegacy(encrypt, id0, '');
      } on PdfOpenException {
        throw const PdfOpenException(PdfOpenError.encrypted);
      }
    }
    return _openLegacy(encrypt, id0, password);
  }

  static PdfSecurity _openLegacy(
    PdfCosDict encrypt,
    PdfCos? id0,
    String password,
  ) {
    final int rev = pdfCosInt(encrypt['R']) ?? 2;
    final int lengthBits = pdfCosInt(encrypt['Length']) ?? 40;
    final int keyLen = (lengthBits / 8).round().clamp(5, 16);
    final Uint8List o = _stringBytes(encrypt['O']);
    final Uint8List u = _stringBytes(encrypt['U']);
    final int p = _signedPermissions(encrypt) ?? -1;
    final bool encryptMetadata = encrypt['EncryptMetadata'] is! PdfCosBool
        ? true
        : (encrypt['EncryptMetadata'] as PdfCosBool).value;
    final Uint8List id = id0 is PdfCosString ? id0.bytes : Uint8List(0);
    final Uint8List key = _fileKey(
      password,
      o,
      p,
      id,
      keyLen,
      rev,
      encryptMetadata,
    );
    if (!_userOk(key, u, id, rev)) {
      throw const PdfOpenException(PdfOpenError.wrongPassword);
    }
    final String cfm = _cfm(encrypt);
    return PdfSecurity._(
      revision: rev,
      key: key,
      permissions: p,
      encryptMetadata: encryptMetadata,
      aes: cfm == 'AESV2' || cfm == 'AESV3',
      filter: 'Standard',
    );
  }

  static PdfSecurity _openAes256(
    PdfCosDict encrypt, {
    required int revision,
    String? password,
  }) {
    final u = _passwordRecord(encrypt['U']);
    final ue = _stringBytes(encrypt['UE']);
    final o = _passwordRecord(encrypt['O']);
    final oe = _stringBytes(encrypt['OE']);
    final perms = _stringBytes(encrypt['Perms']);
    final declaredPermissions = _signedPermissions(encrypt);
    final metadataEntry = encrypt['EncryptMetadata'];
    final encryptMetadata = metadataEntry is! PdfCosBool || metadataEntry.value;
    if (revision == 6 &&
        (pdfCosInt(encrypt['V']) != 5 ||
            (encrypt['Length'] != null &&
                pdfCosInt(encrypt['Length']) != 256) ||
            declaredPermissions == null ||
            declaredPermissions < -0x80000000 ||
            declaredPermissions > 0x7fffffff ||
            (metadataEntry != null && metadataEntry is! PdfCosBool) ||
            perms.length != 16)) {
      throw const PdfOpenException(
        PdfOpenError.unsupportedHandler,
        'Invalid AES-256 encryption dictionary',
      );
    }
    if (u.length != 48 ||
        o.length != 48 ||
        ue.length != 32 ||
        oe.length != 32) {
      throw const PdfOpenException(
        PdfOpenError.unsupportedHandler,
        'Invalid AES-256 password record',
      );
    }
    final cryptFilters = revision == 6
        ? _Aes256CryptFilters.read(encrypt)
        : null;
    Uint8List? key;
    final supplied = password ?? '';
    for (final pass in _passwords(supplied, revision)) {
      key =
          _tryAes256(pass, u, ue, revision) ??
          _tryAes256(pass, o, oe, revision, ownerUserRecord: u);
      if (key != null) break;
    }
    if (key == null) {
      throw PdfOpenException(
        password == null ? PdfOpenError.encrypted : PdfOpenError.wrongPassword,
      );
    }
    final permissions = declaredPermissions ?? -1;
    if (revision == 6) {
      _verifyPermissions(key, perms, permissions, encryptMetadata);
    }
    return PdfSecurity._(
      revision: revision,
      key: key,
      permissions: permissions,
      encryptMetadata: encryptMetadata,
      aes: true,
      filter: 'Standard',
      cryptFilters: cryptFilters,
    );
  }

  /// Acrobat pads the 48-byte AES-256 records with zeros to 127 bytes. Other
  /// trailing data stays in place, so the length check still rejects it.
  static Uint8List _passwordRecord(PdfCos? value) {
    final bytes = _stringBytes(value);
    if (bytes.length <= 48) return bytes;
    for (var i = 48; i < bytes.length; i++) {
      if (bytes[i] != 0) return bytes;
    }
    return Uint8List.sublistView(bytes, 0, 48);
  }

  /// SASLprep is required by ISO 32000-2. Some writers, including qpdf,
  /// also accept literal UTF-8 bytes when creating or unlocking PDFs.
  static Iterable<Uint8List> _passwords(String password, int revision) sync* {
    final raw = _passwordBytes(password);
    if (revision == 6 && password.length <= 4096) {
      final prepared = preparePdfPassword(password);
      if (prepared != null && prepared != password) {
        final normalized = _passwordBytes(prepared);
        if (normalized.length != raw.length ||
            !_prefixEq(normalized, raw, normalized.length)) {
          yield normalized;
        }
      }
    }
    yield raw;
  }

  static Uint8List _passwordBytes(String password) {
    // At most the first 127 UTF-8 bytes are used; leave room for a
    // surrogate pair crossing the first 127 UTF-16 code units.
    final prefix = password.length <= 128
        ? password
        : password.substring(0, 128);
    final bytes = utf8.encode(prefix);
    return Uint8List.sublistView(
      bytes,
      0,
      bytes.length < 127 ? bytes.length : 127,
    );
  }

  static Uint8List? _tryAes256(
    Uint8List password,
    Uint8List record,
    Uint8List wrappedKey,
    int revision, {
    Uint8List? ownerUserRecord,
  }) {
    final validation = _aes256Hash(
      password,
      Uint8List.sublistView(record, 32, 40),
      ownerUserRecord,
      revision,
    );
    if (!_prefixEq(validation, record, 32)) return null;
    final key = _aes256Hash(
      password,
      Uint8List.sublistView(record, 40, 48),
      ownerUserRecord,
      revision,
    );
    return Aes.cbcDecrypt(key, Uint8List(16), wrappedKey, unpad: false);
  }

  /// ISO 32000-2 Algorithm 2.B, including validation and key salt inputs.
  static Uint8List _aes256Hash(
    Uint8List password,
    Uint8List salt,
    Uint8List? ownerUserRecord,
    int revision,
  ) {
    final userLength = ownerUserRecord?.length ?? 0;
    final initial = Uint8List(password.length + 8 + userLength)
      ..setAll(0, password)
      ..setAll(password.length, salt);
    if (ownerUserRecord != null) {
      initial.setAll(password.length + 8, ownerUserRecord);
    }
    var digest = sha256.convert(initial).bytes;
    if (revision == 5) return Uint8List.fromList(digest);
    // K0 is at most 127 + 64 + 48 bytes and K1 has 64 repetitions.
    // The last cipher byte bounds termination at 287 rounds.
    var round = 0;
    var lastByte = 0;
    do {
      final sequenceLength = password.length + digest.length + userLength;
      final data = Uint8List(sequenceLength * 64)
        ..setAll(0, password)
        ..setAll(password.length, digest);
      if (ownerUserRecord != null) {
        data.setAll(password.length + digest.length, ownerUserRecord);
      }
      // Double the already-filled prefix to form the 64 repetitions.
      for (var length = sequenceLength; length < data.length; length *= 2) {
        data.setRange(length, length * 2, data);
      }
      final digestBytes = Uint8List.fromList(digest);
      final cipher = Aes.cbcEncrypt(
        Uint8List.sublistView(digestBytes, 0, 16),
        Uint8List.sublistView(digestBytes, 16, 32),
        data,
        pad: false,
      );
      // A big-endian byte string modulo three equals its byte sum modulo
      // three because 256 has remainder one.
      var remainder = 0;
      for (var i = 0; i < 16; i++) {
        remainder += cipher[i];
      }
      final algorithm = switch (remainder % 3) {
        0 => sha256,
        1 => sha384,
        _ => sha512,
      };
      digest = algorithm.convert(cipher).bytes;
      lastByte = cipher.last;
      round++;
    } while (round < 64 || lastByte > round - 32);
    return Uint8List.fromList(digest.sublist(0, 32));
  }

  /// ISO 32000-2 Algorithm 13 authenticates the permissions dictionary.
  static void _verifyPermissions(
    Uint8List key,
    Uint8List encrypted,
    int permissions,
    bool encryptMetadata,
  ) {
    final decoded = Uint8List(16);
    Aes(key).decryptBlock(encrypted, 0, decoded, 0);
    final flags = ByteData.sublistView(decoded).getInt32(0, Endian.little);
    if (flags != permissions ||
        decoded[4] != 0xff ||
        decoded[5] != 0xff ||
        decoded[6] != 0xff ||
        decoded[7] != 0xff ||
        decoded[8] != (encryptMetadata ? 0x54 : 0x46) ||
        decoded[9] != 0x61 ||
        decoded[10] != 0x64 ||
        decoded[11] != 0x62) {
      throw const PdfOpenException(
        PdfOpenError.unsupportedHandler,
        'Invalid AES-256 permissions',
      );
    }
  }

  /// Decrypts a PDF string for [id]/[gen].
  Uint8List decrypt(Uint8List data, int id, int gen) {
    if (revision >= 5) {
      return _cryptFilters?.strings == false ? data : _decryptAes256(data);
    }
    final Uint8List objKey = _objectKey(id, gen);
    if (aes) {
      if (data.length < 16) {
        return data;
      }
      final Uint8List iv = data.sublist(0, 16);
      return Aes.cbcDecrypt(objKey, iv, data.sublist(16));
    }
    return PdfRc4.crypt(objKey, data);
  }

  /// Decrypts a stream using its selected filter and metadata policy.
  Uint8List decryptStream(
    PdfCosStream stream,
    int id,
    int gen, {
    required PdfCos? Function(PdfCos?) resolve,
  }) {
    final type = pdfCosName(resolve(stream.dict['Type']));
    if (type == 'XRef' || (!encryptMetadata && type == 'Metadata')) {
      return stream.raw;
    }
    final filters = _cryptFilters;
    if (filters == null) return decrypt(stream.raw, id, gen);
    final filter = resolve(stream.dict['Filter']);
    final isArray = filter is PdfCosArray;
    final names = isArray ? filter.items : [filter];
    bool enabled = type == 'EmbeddedFile' ? filters.embedded : filters.streams;
    for (final (index, item) in names.indexed) {
      if (pdfCosName(resolve(item)) != 'Crypt') continue;
      if (index != 0) {
        throw const PdfOpenException(
          PdfOpenError.unsupportedHandler,
          'Crypt must be the first stream filter',
        );
      }
      final parms = resolve(stream.dict['DecodeParms']);
      final first = isArray && parms is PdfCosArray
          ? (parms.items.isEmpty ? null : resolve(parms.items.first))
          : parms;
      if (first != null && first is! PdfCosNull && first is! PdfCosDict) {
        throw const PdfOpenException(
          PdfOpenError.unsupportedHandler,
          'Invalid crypt filter parameters',
        );
      }
      enabled = filters.isEncrypted(
        resolve(first is PdfCosDict ? first['Name'] : null),
      );
    }
    return enabled ? _decryptAes256(stream.raw) : stream.raw;
  }

  Uint8List _decryptAes256(Uint8List data) {
    if (revision == 5) {
      // Preserve the legacy handler's treatment of malformed short strings.
      if (data.length < 16) return data;
      return Aes.cbcDecrypt(
        key,
        Uint8List.sublistView(data, 0, 16),
        Uint8List.sublistView(data, 16),
      );
    }
    if (data.isEmpty) return data;
    if (data.length < 32 || data.length % 16 != 0) {
      throw const PdfOpenException(
        PdfOpenError.badXref,
        'Invalid AES-256 ciphertext length',
      );
    }
    final clear = Aes.cbcDecrypt(
      key,
      Uint8List.sublistView(data, 0, 16),
      Uint8List.sublistView(data, 16),
      unpad: false,
    );
    final padding = clear.last;
    if (padding < 1 ||
        padding > 16 ||
        !Uint8List.sublistView(
          clear,
          clear.length - padding,
        ).every((byte) => byte == padding)) {
      throw const PdfOpenException(
        PdfOpenError.badXref,
        'Invalid AES-256 ciphertext padding',
      );
    }
    return Uint8List.sublistView(clear, 0, clear.length - padding);
  }

  Uint8List _objectKey(int id, int gen) {
    final int extra = aes ? 4 : 0;
    final Uint8List buf = Uint8List(key.length + 5 + extra);
    buf.setAll(0, key);
    buf[key.length] = id & 0xFF;
    buf[key.length + 1] = (id >> 8) & 0xFF;
    buf[key.length + 2] = (id >> 16) & 0xFF;
    buf[key.length + 3] = gen & 0xFF;
    buf[key.length + 4] = (gen >> 8) & 0xFF;
    if (aes) {
      buf[key.length + 5] = 0x73;
      buf[key.length + 6] = 0x41;
      buf[key.length + 7] = 0x6C;
      buf[key.length + 8] = 0x54;
    }
    final Uint8List md = Uint8List.fromList(md5.convert(buf).bytes);
    final int n = (key.length + 5).clamp(0, 16);
    return md.sublist(0, n);
  }

  static const List<int> _pad = <int>[
    0x28,
    0xBF,
    0x4E,
    0x5E,
    0x4E,
    0x75,
    0x8A,
    0x41,
    0x64,
    0x00,
    0x4E,
    0x56,
    0xFF,
    0xFA,
    0x01,
    0x08,
    0x2E,
    0x2E,
    0x00,
    0xB6,
    0xD0,
    0x68,
    0x3E,
    0x80,
    0x2F,
    0x0C,
    0xA9,
    0xFE,
    0x64,
    0x53,
    0x69,
    0x7A,
  ];

  static Uint8List _padPassword(String password) {
    final Uint8List raw = Uint8List.fromList(latin1.encode(password));
    final Uint8List out = Uint8List(32);
    final int n = raw.length < 32 ? raw.length : 32;
    out.setRange(0, n, raw);
    if (n < 32) {
      out.setRange(n, 32, _pad);
    }
    return out;
  }

  static Uint8List _fileKey(
    String password,
    Uint8List o,
    int p,
    Uint8List id,
    int keyLen,
    int rev,
    bool encryptMetadata,
  ) {
    final BytesBuilder buf = BytesBuilder(copy: false)
      ..add(_padPassword(password))
      ..add(o.length >= 32 ? o.sublist(0, 32) : o)
      ..addByte(p & 0xFF)
      ..addByte((p >> 8) & 0xFF)
      ..addByte((p >> 16) & 0xFF)
      ..addByte((p >> 24) & 0xFF)
      ..add(id);
    if (rev >= 4 && !encryptMetadata) {
      buf.add(<int>[0xFF, 0xFF, 0xFF, 0xFF]);
    }
    var hash = md5.convert(buf.takeBytes()).bytes;
    if (rev >= 3) {
      for (int i = 0; i < 50; i++) {
        hash = md5.convert(hash.sublist(0, keyLen)).bytes;
      }
    }
    return Uint8List.fromList(hash.sublist(0, keyLen));
  }

  static bool _userOk(Uint8List key, Uint8List u, Uint8List id, int rev) {
    if (rev == 2) {
      final Uint8List check = PdfRc4.crypt(key, Uint8List.fromList(_pad));
      return _prefixEq(check, u, 32);
    }
    final BytesBuilder buf = BytesBuilder(copy: false)
      ..add(_pad)
      ..add(id);
    final hash = Uint8List.fromList(md5.convert(buf.takeBytes()).bytes);
    var out = PdfRc4.crypt(key, hash);
    for (int i = 1; i <= 19; i++) {
      final Uint8List xorKey = Uint8List.fromList(<int>[
        for (final int b in key) b ^ i,
      ]);
      out = PdfRc4.crypt(xorKey, out);
    }
    return _prefixEq(out, u, 16);
  }

  static bool _prefixEq(Uint8List a, Uint8List b, int n) {
    if (a.length < n || b.length < n) {
      return false;
    }
    var difference = 0;
    for (int i = 0; i < n; i++) {
      difference |= a[i] ^ b[i];
    }
    return difference == 0;
  }

  /// `/P` is a signed 32-bit bit mask, but some writers serialize it as an
  /// unsigned value (for example 4294967292 for -4).
  static int? _signedPermissions(PdfCosDict encrypt) {
    var value = pdfCosInt(encrypt['P']);
    if (value != null && value > 0x7fffffff && value <= 0xffffffff) {
      value -= 0x100000000;
    }
    return value;
  }

  static Uint8List _stringBytes(PdfCos? value) {
    return value is PdfCosString ? value.bytes : Uint8List(0);
  }

  static String _cfm(PdfCosDict encrypt) {
    final PdfCos? stm = encrypt['StmF'] ?? encrypt['StrF'];
    final String name = pdfCosName(stm) ?? 'StdCF';
    final PdfCos? cf = encrypt['CF'];
    if (cf is PdfCosDict) {
      final PdfCos? entry = cf[name];
      if (entry is PdfCosDict) {
        return pdfCosName(entry['CFM']) ?? 'V2';
      }
    }
    return 'V2';
  }
}

/// The Revision 6 handler permits AESV3 and the unencrypted Identity filter.
class _Aes256CryptFilters {
  _Aes256CryptFilters._(
    this.filters,
    this.streams,
    this.strings,
    this.embedded,
  );

  final PdfCosDict? filters;
  final bool streams;
  final bool strings;
  final bool embedded;

  static _Aes256CryptFilters read(PdfCosDict encrypt) {
    final value = encrypt['CF'];
    if (value != null && value is! PdfCosDict) {
      throw const PdfOpenException(
        PdfOpenError.unsupportedHandler,
        'Invalid AES-256 crypt filter dictionary',
      );
    }
    final dict = value as PdfCosDict?;
    final streams = _isEncrypted(dict, encrypt['StmF']);
    final strings = _isEncrypted(dict, encrypt['StrF']);
    final embedded = encrypt['EFF'] == null
        ? streams
        : _isEncrypted(dict, encrypt['EFF']);
    return _Aes256CryptFilters._(dict, streams, strings, embedded);
  }

  bool isEncrypted(PdfCos? filter) => _isEncrypted(filters, filter);

  static bool _isEncrypted(PdfCosDict? filters, PdfCos? filter) {
    final name = pdfCosName(filter);
    if (filter == null || name == 'Identity') return false;
    final entry = name == null ? null : filters?[name];
    if (entry is PdfCosDict) {
      switch (pdfCosName(entry['CFM'])) {
        case null:
        case 'None':
          return false;
        case 'AESV3':
          return true;
      }
    }
    throw const PdfOpenException(
      PdfOpenError.unsupportedHandler,
      'Unsupported AES-256 crypt filter',
    );
  }
}
