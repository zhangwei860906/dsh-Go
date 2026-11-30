// Host-only isolated renderer for the single authoritative PAW page graph.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'paw_native_release.g.dart';
import 'paw_read_transport.dart';

String _scriptValue(Object? value) =>
    jsonEncode(value)
        .replaceAll('<', r'\u003c')
        .replaceAll('>', r'\u003e')
        .replaceAll('&', r'\u0026')
        .replaceAll('\u2028', r'\u2028')
        .replaceAll('\u2029', r'\u2029');

String _nonce() {
  final random = Random.secure();
  return List.generate(24, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

class PawNativeDocument {
  PawNativeDocument._(this.html, this.nonce, this.available);
  final String html;
  final String nonce;
  final Set<String> available;
  final Set<int> _pending = {};
  int _lastId = 0;
  bool _closed = false;

  factory PawNativeDocument.verified(Uint8List bytes, Set<String> actions) {
    if (sha256.convert(bytes).toString() != pawExpectedSiteSha256 ||
        sha256.convert(utf8.encode(pawReadonlyAdapter)).toString() != pawExpectedAdapterSha256 ||
        actions.length > 100 ||
        !actions.every(pawReadonlyActionNames.contains)) {
      throw const PawHostException('PAW_ARTIFACT_DIGEST_MISMATCH');
    }
    final source = utf8.decode(bytes);
    const marker = '  <script>\n';
    if (source.split(marker).length != 2 || source.split('<head>').length != 2) {
      throw const PawHostException('PAW_ARTIFACT_INVALID');
    }
    final n = _nonce();
    final caps = Set<String>.unmodifiable(actions);
    final config = _scriptValue({
      'version': pawExpectedVersion,
      'shared_html_sha256': pawExpectedSiteSha256,
      'read_only': true,
      'available_read_actions': caps.toList(),
      'available_write_actions': <String>[],
    });
    final child = source
        .replaceFirst(
          '<head>',
          '<head><meta http-equiv="Content-Security-Policy" content="default-src \'none\'; script-src \'unsafe-inline\'; style-src \'unsafe-inline\'; img-src data:; connect-src \'none\'; object-src \'none\'; frame-src \'none\'; base-uri \'none\'; form-action \'none\'">',
        )
        .replaceFirst(marker, '<script>window.__PAW_DSH_BOOT__=$config;$pawReadonlyAdapter</script>\n$marker');
    final childJson = _scriptValue(child);
    final capsJson = _scriptValue(caps.toList());
    // Only the parent can see the channel nonce. The pinned page is in an
    // opaque sandbox without network, same-origin access, popups or forms.
    final wrapper =
        '''<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; frame-src 'self' about:; connect-src 'none'; base-uri 'none'; form-action 'none'; object-src 'none'">
<style>html,body{margin:0;width:100%;height:100%;overflow:hidden}iframe{display:block;border:0;width:100%;height:100%}</style></head>
<body><iframe id="paw" sandbox="allow-scripts" title="PAW"></iframe><script>
(()=>{'use strict';
const nonce="$n",allowed=new Set($capsJson),frame=document.getElementById('paw'),pending=new Set();let last=0;
window.__pawNativeReply=r=>{if(!r||r.nonce!==nonce||!pending.delete(r.id))return;const {nonce:ignored,...payload}=r;frame.contentWindow.postMessage({type:'paw-dsh-read-reply-v1',...payload},'*');};
window.addEventListener('message',e=>{
 const m=e.data;if(e.source!==frame.contentWindow||e.origin!=='null'||!m||m.type!=='paw-dsh-read-v1'||!Number.isSafeInteger(m.id)||m.id<=last||!allowed.has(m.action)||!m.args||typeof m.args!=='object'||Array.isArray(m.args))return;
 const wire=JSON.stringify({nonce,id:m.id,action:m.action,args:m.args});
 if(new TextEncoder().encode(wire).length>530000||pending.size>=8)return;
 last=m.id;pending.add(m.id);try{window.PawHostNative.postMessage(wire);}catch{window.__pawNativeReply({nonce,id:m.id,ok:false,code:'DSH_HOST_DISPOSED'});}
});
frame.srcdoc=$childJson;
})();</script></body></html>''';
    return PawNativeDocument._(wrapper, n, caps);
  }

  /// No URL, method, tool name, script or credential is accepted from a page.
  Map<String, Object?>? accept(String message) {
    if (_closed || message.length > 530000 || utf8.encode(message).length > 530000 || _pending.length >= 8) return null;
    try {
      final m = jsonDecode(message);
      if (m is! Map<String, Object?> ||
          m.length != 4 ||
          m['nonce'] != nonce ||
          m['id'] is! int ||
          (m['id'] as int) <= _lastId ||
          m['action'] is! String ||
          !available.contains(m['action']) ||
          m['args'] is! Map<String, Object?>) {
        return null;
      }
      final id = m['id'] as int;
      _lastId = id;
      _pending.add(id);
      return m;
    } catch (_) {
      return null;
    }
  }

  String? reply(int id, {Map<String, Object?>? payload, String? code}) {
    if (_closed || !_pending.remove(id)) return null;
    final error = code != null && RegExp(r'^(PAW|DSH)_[A-Z_]+$').hasMatch(code) ? code : 'DSH_ORIGINAL_READ_FAILED';
    final reply = <String, Object?>{'nonce': nonce, 'id': id, 'ok': payload != null};
    if (payload != null) {
      reply['payload'] = payload;
    } else {
      reply['code'] = error;
    }
    return 'window.__pawNativeReply?.(${_scriptValue(reply)});';
  }

  void close() {
    _closed = true;
    _pending.clear();
  }
}
