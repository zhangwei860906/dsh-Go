// The owner's approval key: a P-256 key that lives in this phone's Keychain and
// signs exactly one release manifest at a time.
//
// Why here and not in the native shell: `scripts/paw_mobile_release_authority.py`
// verifies a DER ECDSA signature over the canonical approval payload with the
// owner public key enrolled under /Library/Application Support/PAWReleaseAuthority.
// pointycastle is already a dependency, signs in pure Dart on every platform, and
// keeps the whole primitive unit-testable without a device.
//
// The key is software, protected by the Keychain (this device only). It is not a
// Secure Enclave key; an attacker with the unlocked phone's Keychain can sign.
// That is the same boundary as the app's other saved credentials and is stated
// rather than implied.

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/export.dart';

import '../secrets/secure_storage.dart';

/// Keychain entry holding the 32-byte P-256 seed (base64).
const ownerApprovalStorageKey = 'paw.release.owner-approval.p256.v1';

/// Must match the authority's `paw.mobile.release.owner-approval.v1`.
const deviceEvidenceSignatureSchema = 'paw.mobile.release.device-evidence-signature.v1';

const ownerApprovalSchema = 'paw.mobile.release.owner-approval.v1';

/// How long an approval stays valid. The authority rejects anything over 900 s.
const ownerApprovalMaxLifetimeSeconds = 900;

/// Where the owner key seed lives. Tests use memory; the app uses the Keychain.
abstract interface class OwnerKeyStorage {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
}

/// [OwnerKeyStorage] over the app's existing secret storage.
class SecureOwnerKeyStorage implements OwnerKeyStorage {
  const SecureOwnerKeyStorage([this._storage = const AppSecureStorage()]);

  final AppSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);
}

/// A value the authority would refuse, caught before anything is signed.
class OwnerApprovalError extends FormatException {
  const OwnerApprovalError(super.message);
}

/// The identity of one enrolled owner device.
///
/// The public key is a PEM SubjectPublicKeyInfo (what the one-time enrolment
/// reads); [keyId] is a short stable handle for records that must not hold the
/// key itself.
class OwnerApprovalKey {
  OwnerApprovalKey([this._storage = const SecureOwnerKeyStorage()]);

  final OwnerKeyStorage _storage;

  static final ECDomainParameters _domain = ECDomainParameters('prime256v1');

  /// `1.2.840.10045.2.1` (ecPublicKey), `1.2.840.10045.3.1.7` (prime256v1).
  static const List<int> _spkiPrefix = [
    0x30,
    0x59,
    0x30,
    0x13,
    0x06,
    0x07,
    0x2a,
    0x86,
    0x48,
    0xce,
    0x3d,
    0x02,
    0x01,
    0x06,
    0x08,
    0x2a,
    0x86,
    0x48,
    0xce,
    0x3d,
    0x03,
    0x01,
    0x07,
    0x03,
    0x42,
    0x00,
  ];

  /// Loads the saved key or creates one. Creation is the only time the seed is
  /// written; reading never rewrites it, so two callers cannot race a rotation.
  Future<ECPrivateKey> _key({bool create = true}) async {
    final saved = await _storage.read(ownerApprovalStorageKey);
    if (saved != null) {
      final seed = base64Decode(saved);
      if (seed.length != 32) {
        throw const OwnerApprovalError('saved owner key is not 32 bytes');
      }
      return _privateKeyFrom(seed);
    }
    if (!create) throw const OwnerApprovalError('no existing owner key for device evidence');
    final seed = Uint8List(32);
    final random = Random.secure();
    for (var i = 0; i < seed.length; i++) {
      seed[i] = random.nextInt(256);
    }
    final key = _privateKeyFrom(seed);
    await _storage.write(ownerApprovalStorageKey, base64Encode(seed));
    return key;
  }

  ECPrivateKey _privateKeyFrom(List<int> seed) {
    final d = _bigInt(seed);
    if (d == BigInt.zero || d >= _domain.n) {
      throw const OwnerApprovalError('owner key seed out of range');
    }
    return ECPrivateKey(d, _domain);
  }

  /// 04 || X || Y, the uncompressed point.
  Uint8List _point(ECPrivateKey key) {
    final q = key.parameters!.G * key.d;
    if (q == null || q.isInfinity) {
      throw const OwnerApprovalError('owner public point is invalid');
    }
    return q.getEncoded(false);
  }

  /// The DER SubjectPublicKeyInfo, exactly what `openssl pkey -pubin` reads.
  Future<Uint8List> publicKeyDer() async {
    final point = _point(await _key());
    return Uint8List.fromList([..._spkiPrefix, ...point]);
  }

  /// A PEM the one-time enrolment can read as-is.
  Future<String> publicKeyPem() async {
    final b64 = base64Encode(await publicKeyDer());
    final lines = <String>[];
    for (var i = 0; i < b64.length; i += 64) {
      lines.add(b64.substring(i, i + 64 > b64.length ? b64.length : i + 64));
    }
    return '-----BEGIN PUBLIC KEY-----\n${lines.join('\n')}\n-----END PUBLIC KEY-----\n';
  }

  /// sha256 of the SPKI DER; a stable handle for the enrolled key.
  Future<String> keyId() async => crypto.sha256.convert(await publicKeyDer()).toString();

  /// Signs the canonical bytes of [payload] and returns the base64 DER signature.
  ///
  /// The payload is rebuilt and validated here rather than trusted from the
  /// caller, so a caller cannot sign a document the authority would read
  /// differently (extra fields, reordered keys, a stale window).
  Future<String> signCanonical(Map<String, Object?> payload) async {
    final canonical = canonicalOwnerApproval(payload);
    return _sign(canonical, await _key());
  }

  /// Signs readback evidence only, using the existing key without enrolling a device.
  Future<String> signDeviceEvidenceDigest(String digest) async {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)) {
      throw const OwnerApprovalError('invalid device evidence digest');
    }
    final bytes = Uint8List.fromList(utf8.encode('$deviceEvidenceSignatureSchema\n$digest'));
    return _sign(bytes, await _key(create: false));
  }

  String _sign(Uint8List canonical, ECPrivateKey key) {
    final signer = ECDSASigner(SHA256Digest(), HMac(SHA256Digest(), 64));
    signer.init(true, PrivateKeyParameter<ECPrivateKey>(key));
    final signature = signer.generateSignature(canonical) as ECSignature;
    return base64Encode(encodeDerSignature(signature.r, signature.s));
  }

  /// Verifies a signature with the enrolled public key. Used by tests and by the
  /// in-app self check that the Keychain key still matches the enrolment.
  Future<bool> verifyCanonical(Map<String, Object?> payload, String base64Signature) async {
    final key = await _key();
    final public = ECPublicKey(key.parameters!.G * key.d, _domain);
    final (r, s) = decodeDerSignature(base64Decode(base64Signature));
    final verifier = ECDSASigner(SHA256Digest());
    verifier.init(false, PublicKeyParameter<ECPublicKey>(public));
    return verifier.verifySignature(canonicalOwnerApproval(payload), ECSignature(r, s));
  }
}

/// The one document an owner signs. Field set and order are fixed by the
/// authority; adding a field here would make the signature unverifiable there.
Map<String, Object?> ownerApprovalPayload({
  required String manifestSha256,
  required String ownerDeviceId,
  required String nonce,
  required int issuedAt,
  required int expiresAt,
}) {
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(manifestSha256)) {
    throw const OwnerApprovalError('manifest sha256 must be 64 lowercase hex');
  }
  if (!RegExp(r'^[0-9a-f]{32,128}$').hasMatch(nonce)) {
    throw const OwnerApprovalError('nonce must be 32-128 lowercase hex');
  }
  if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+-]{0,127}$').hasMatch(ownerDeviceId)) {
    throw const OwnerApprovalError('owner device id must be an ASCII id');
  }
  final lifetime = expiresAt - issuedAt;
  if (lifetime <= 0 || lifetime > ownerApprovalMaxLifetimeSeconds) {
    throw const OwnerApprovalError('approval window must be 1-900 seconds');
  }
  return {
    'schema': ownerApprovalSchema,
    'manifest_sha256': manifestSha256,
    'owner_device_id': ownerDeviceId,
    'nonce': nonce,
    'issued_at': issuedAt,
    'expires_at': expiresAt,
  };
}

/// Python's `json.dumps(..., ensure_ascii=False, sort_keys=True, separators=(',', ':'))`.
///
/// The authority signs and verifies exactly that encoding. Sorting and compact
/// separators are the whole contract; there is no trailing newline.
Uint8List canonicalOwnerApproval(Map<String, Object?> payload) {
  const required = {'schema', 'manifest_sha256', 'owner_device_id', 'nonce', 'issued_at', 'expires_at'};
  if (payload.length != required.length || !payload.keys.every(required.contains)) {
    throw const OwnerApprovalError('approval payload field set is not the fixed one');
  }
  if (payload['schema'] != ownerApprovalSchema) {
    throw const OwnerApprovalError('approval payload schema mismatch');
  }
  final sorted = <String, Object?>{};
  for (final name in required.toList()..sort()) {
    sorted[name] = payload[name];
  }
  return Uint8List.fromList(utf8.encode(jsonEncode(sorted)));
}

/// ASN.1 DER `SEQUENCE { INTEGER r, INTEGER s }`.
Uint8List encodeDerSignature(BigInt r, BigInt s) {
  List<int> integer(BigInt value, String name) {
    if (value.isNegative) throw OwnerApprovalError('$name is negative');
    final bytes = <int>[];
    var current = value;
    while (current > BigInt.zero) {
      bytes.insert(0, (current & BigInt.from(0xff)).toInt());
      current = current >> 8;
    }
    if (bytes.isEmpty) bytes.add(0);
    if (bytes.first & 0x80 != 0) bytes.insert(0, 0);
    return [0x02, bytes.length, ...bytes];
  }

  final body = [...integer(r, 'r'), ...integer(s, 's')];
  if (body.length > 0x7f) throw const OwnerApprovalError('signature too long');
  return Uint8List.fromList([0x30, body.length, ...body]);
}

/// Reads back what [encodeDerSignature] wrote.
(BigInt, BigInt) decodeDerSignature(List<int> der) {
  var offset = 0;
  int next() {
    if (offset >= der.length) throw const OwnerApprovalError('signature truncated');
    return der[offset++];
  }

  BigInt number() {
    if (next() != 0x02) throw const OwnerApprovalError('signature is not two integers');
    final length = next();
    if (length == 0 || offset + length > der.length) {
      throw const OwnerApprovalError('signature integer truncated');
    }
    var value = BigInt.zero;
    for (var i = 0; i < length; i++) {
      value = (value << 8) | BigInt.from(der[offset++]);
    }
    return value;
  }

  if (next() != 0x30) throw const OwnerApprovalError('signature is not a sequence');
  final length = next();
  if (offset + length != der.length) throw const OwnerApprovalError('signature length mismatch');
  return (number(), number());
}

BigInt _bigInt(List<int> bytes) {
  var value = BigInt.zero;
  for (final byte in bytes) {
    value = (value << 8) | BigInt.from(byte);
  }
  return value;
}
