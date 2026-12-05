// The one-time enrolment surface: the public half of the key this phone signs
// a unified release with. The private half never leaves the Keychain, so the
// administrator needs exactly this string once.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../update/owner_approval.dart';
import '../common/app_dialog.dart';

/// Overridable so tests never touch the real Keychain.
final ownerApprovalKeyProvider = Provider<OwnerApprovalKey>((_) => OwnerApprovalKey());

Future<void> showReleaseOwnerKeyDialog(BuildContext context) =>
    showAppDialog<void>(context: context, builder: (_) => const ReleaseOwnerKeyDialog());

class ReleaseOwnerKeyDialog extends ConsumerStatefulWidget {
  const ReleaseOwnerKeyDialog({super.key});

  @override
  ConsumerState<ReleaseOwnerKeyDialog> createState() => _ReleaseOwnerKeyDialogState();
}

class _ReleaseOwnerKeyDialogState extends ConsumerState<ReleaseOwnerKeyDialog> {
  late final Future<String> _pem;
  bool _copied = false;

  @override
  void initState() {
    super.initState();
    _pem = ref.read(ownerApprovalKeyProvider).publicKeyPem();
  }

  Future<void> _copy(String pem) async {
    try {
      await Clipboard.setData(ClipboardData(text: pem));
    } catch (_) {
      return;
    }
    if (mounted) setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return AlertDialog(
      title: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.releaseOwnerKeyTitle),
          const SizedBox(height: 4),
          Text(l10n.releaseOwnerKeySubtitle, style: theme.textTheme.bodySmall),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: FutureBuilder<String>(
          future: _pem,
          builder: (context, snapshot) {
            if (snapshot.hasError) return Text(l10n.releaseOwnerKeyUnavailable);
            final pem = snapshot.data;
            if (pem == null) {
              return const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              );
            }
            return SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.releaseOwnerKeyBody, style: theme.textTheme.bodyMedium),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: SelectableText(
                      pem,
                      key: const ValueKey('release-owner-key-pem'),
                      style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.releaseOwnerKeyClose)),
        FutureBuilder<String>(
          future: _pem,
          builder: (context, snapshot) => FilledButton(
            onPressed: snapshot.hasData && !_copied ? () => unawaited(_copy(snapshot.data!)) : null,
            child: Text(_copied ? l10n.releaseOwnerKeyCopied : l10n.releaseOwnerKeyCopy),
          ),
        ),
      ],
    );
  }
}
