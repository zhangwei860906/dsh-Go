// PAW trading entry: obtain a ONE-TIME handoff from the selected DSH host.
//
// The DSH host already admitted this request as its owner connection
// (`principal.kind === 'owner'`) and mints a 60s ticket bound to the DSH
// subject and to `paw-trading`. This code only carries the resulting URL to the
// WebView. It never sees, stores or forwards a password, an Owner cookie or an
// API token; the PAW origin sets its own HttpOnly cookies on the one document
// navigation and redirects to /paw/mobile.
//
// Every failure is recoverable: the caller falls back to the existing PAW
// Owner login entry instead of inventing a second sign-in UI.
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';

enum PawTradingEntryCode {
  /// No live DSH host connection is available.
  noHost,

  /// The host has no `/dsh-go/v1/paw-trading/handoff` route mounted.
  routeUnavailable,

  /// The DSH owner connection was refused (401/403).
  unauthorized,

  /// The host answered, but not with a usable handoff.
  invalid,

  /// The handoff is already expired when it reaches this device.
  expired,

  /// The host could not be reached.
  unreachable,
}

class PawTradingEntryException implements Exception {
  const PawTradingEntryException(this.code, [this.status]);
  final PawTradingEntryCode code;
  final int? status;
  @override
  String toString() => 'PAW trading entry: ${code.name} (${status ?? "no response"})';
}

class PawTradingHandoff {
  const PawTradingHandoff({required this.uri, required this.expiresAt, this.dshSubject});
  final Uri uri;
  final DateTime expiresAt;
  final String? dshSubject;
}

class PawTradingEntry {
  PawTradingEntry({required this.entry, this.connection, this.timeout = const Duration(seconds: 6)});

  /// The exact PAW origin the app already opens (`https://…/paw/mobile`).
  final Uri entry;
  final DshConnection? connection;
  final Duration timeout;

  static const String handoffPath = '/dsh-go/v1/paw-trading/handoff';

  Future<PawTradingHandoff> resolve() async {
    final host = connection;
    if (host == null) throw const PawTradingEntryException(PawTradingEntryCode.noHost);
    final DshHttpResponse response;
    try {
      response = await host.get(
        handoffPath,
        query: {'base': entry.origin},
        timeout: timeout,
        followRedirects: false,
        maxResponseBytes: 65536,
      );
    } on Object {
      throw const PawTradingEntryException(PawTradingEntryCode.unreachable);
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw PawTradingEntryException(PawTradingEntryCode.unauthorized, response.statusCode);
    }
    if (response.statusCode == 404) {
      throw PawTradingEntryException(PawTradingEntryCode.routeUnavailable, response.statusCode);
    }
    if (response.statusCode != 200 || response.contentType != 'application/json') {
      throw PawTradingEntryException(PawTradingEntryCode.invalid, response.statusCode);
    }
    final Map<String, Object?> body;
    try {
      final value = jsonDecode(response.text);
      body = (value as Map).cast<String, Object?>();
    } on Object {
      throw PawTradingEntryException(PawTradingEntryCode.invalid, response.statusCode);
    }
    if (body['ok'] != true || body['audience'] != 'paw-trading') {
      throw PawTradingEntryException(PawTradingEntryCode.invalid, response.statusCode);
    }
    final uri = Uri.tryParse(body['url'] is String ? body['url'] as String : '');
    // The URL must stay on the exact PAW origin the app is configured for. A
    // host answer for another site is never loaded in this WebView.
    if (uri == null
        || uri.scheme != entry.scheme
        || uri.host != entry.host
        || uri.port != entry.port
        || uri.path != '/paw/sso/enter'
        || uri.queryParameters['ticket']?.isEmpty != false) {
      throw PawTradingEntryException(PawTradingEntryCode.invalid, response.statusCode);
    }
    final expiresAt = DateTime.tryParse(body['expires_at'] is String ? body['expires_at'] as String : '');
    if (expiresAt == null) {
      throw PawTradingEntryException(PawTradingEntryCode.invalid, response.statusCode);
    }
    if (!expiresAt.isAfter(DateTime.now().toUtc())) {
      throw PawTradingEntryException(PawTradingEntryCode.expired, response.statusCode);
    }
    return PawTradingHandoff(
      uri: uri,
      expiresAt: expiresAt,
      dshSubject: body['dsh_subject'] is String ? body['dsh_subject'] as String : null,
    );
  }
}
