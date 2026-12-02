import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// Call on the originating device's original receipt immediately after saving.
Future<void> recordDeviceReceiptTime(File receipt, String ticket) async {
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(ticket)) return;
  try {
    final modified = (await receipt.stat()).modified.toUtc().toIso8601String();
    final digest = sha256.convert(await receipt.readAsBytes()).toString();
    final current = (await receipt.stat()).modified.toUtc().toIso8601String();
    if (current != modified) return;
    final target = File('${receipt.path}.timing');
    final temporary = File('${target.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({
        'schema': 'paw.mobile.release.device-file-time.v1',
        'ticket': ticket,
        'receipt_sha256': digest,
        'file_written_at_device_utc': modified,
      }),
      flush: true,
    );
    await temporary.rename(target.path);
  } on FileSystemException {
    // Timing is optional diagnostics. It never authorizes or prevents delivery.
  }
}
