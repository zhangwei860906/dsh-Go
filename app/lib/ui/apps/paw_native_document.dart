// Host-only isolated renderer for the single authoritative PAW page graph.
// The child is inert bytes in an opaque sandbox; only this parent sees the
// native channel nonce and only allowlisted action names, bounded arguments,
// bounded replies and the host-owned storage bridge cross it.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'paw_native_release.g.dart';
import 'paw_workbench_transport.dart';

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

const _maxWire = 600 * 1024;
const _maxText = 4000;
const _maxStorageValue = 64 * 1024;
const _maxStorageKey = 512;

/// Maximum number of read/write actions the native host will accept from the
/// single shared page graph. 256 covers the current 109/15 contract with room
/// for additive read-only surfaces while keeping a hard upper bound.
const int pawMaxWorkbenchActions = 256;

bool pawActionCountWithinLimit(int reads, int writes) =>
    reads <= pawMaxWorkbenchActions && writes <= pawMaxWorkbenchActions;
final _routePattern = RegExp(r'^#/[A-Za-z0-9_./?=&%#-]{0,300}$');

bool isPawWorkbenchRoute(String? hash) =>
    hash != null && _routePattern.hasMatch(hash);

/// One accepted request from the isolated child. [op] is `read`, `write`,
/// `discuss`, `storage` or `route`. Storage and route carry no reply id.
class PawNativeRequest {
  PawNativeRequest.read(this.id, this.action, this.args)
      : op = 'read',
        text = null,
        pin = null,
        storage = null,
        storageOp = null,
        key = null,
        value = null;
  PawNativeRequest.write(this.id, this.action, this.args)
      : op = 'write',
        text = null,
        pin = null,
        storage = null,
        storageOp = null,
        key = null,
        value = null;
  PawNativeRequest.discuss(this.id, this.text, this.pin)
      : op = 'discuss',
        action = null,
        args = null,
        storage = null,
        storageOp = null,
        key = null,
        value = null;
  PawNativeRequest.storage(this.storage, this.storageOp, this.key, this.value)
      : op = 'storage',
        id = null,
        action = null,
        args = null,
        text = null,
        pin = null;
  PawNativeRequest.route(this.value)
      : op = 'route',
        id = null,
        action = null,
        args = null,
        text = null,
        pin = null,
        storage = null,
        storageOp = null,
        key = null;
  final int? id;
  final String op;
  final String? action;
  final Map<String, Object?>? args;
  final String? text;
  final String? pin;
  final String? storage;
  final String? storageOp;
  final String? key;
  final String? value;
}

class PawNativeDocument {
  PawNativeDocument._(this.html, this.nonce, this.readActions, this.writeActions);
  final String html;
  final String nonce;
  final Set<String> readActions;
  final Set<String> writeActions;
  final Set<int> _pending = {};
  int _lastId = 0;
  bool _closed = false;

  factory PawNativeDocument.verified(
    Uint8List bytes, {
    required Set<String> reads,
    required Set<String> writes,
    required Map<String, Map<String, String>> storage,
    bool readOnly = false,
    String? initialRoute,
  }) {
    if (sha256.convert(bytes).toString() != pawExpectedSiteSha256 ||
        sha256.convert(utf8.encode(pawWorkbenchAdapter)).toString() != pawExpectedAdapterSha256 ||
        !pawActionCountWithinLimit(reads.length, writes.length) ||
        (readOnly && writes.isNotEmpty) ||
        !reads.every(pawReadActionNames.contains) ||
        !writes.every(pawWriteActionNames.contains)) {
      throw const PawHostException('PAW_ARTIFACT_DIGEST_MISMATCH');
    }
    final source = utf8.decode(bytes);
    const marker = '  <script>\n';
    if (source.split(marker).length != 2 || source.split('<head>').length != 2) {
      throw const PawHostException('PAW_ARTIFACT_INVALID');
    }
    final n = _nonce();
    final caps = Set<String>.unmodifiable(reads);
    final writesCaps = Set<String>.unmodifiable(writes);
    final config = _scriptValue({
      'version': pawExpectedVersion,
      'shared_html_sha256': pawExpectedSiteSha256,
      'read_only': readOnly,
      'available_read_actions': caps.toList(),
      'available_write_actions': writesCaps.toList(),
      'storage': {
        'local': storage['local'] ?? const <String, String>{},
        'session': storage['session'] ?? const <String, String>{},
      },
    });
    final initialHash = _scriptValue(isPawWorkbenchRoute(initialRoute) ? initialRoute : null);
    final childRoute = '''
;(()=>{
 const initial=$initialHash;
 if(initial)location.hash=initial;
 const report=()=>parent.postMessage({type:'paw-dsh-route-changed-v1',hash:location.hash||'#/'},'*');
 // A fragment-only link would otherwise resolve using the parent's base URL.
 document.addEventListener('click',event=>{
  if(event.defaultPrevented||event.button!==0||event.metaKey||event.ctrlKey||event.shiftKey||event.altKey)return;
  const hash=event.target?.closest?.('a[href]')?.getAttribute('href');
  if(typeof hash!=='string'||!/^#\\/[A-Za-z0-9_./?=&%#-]{0,300}\$/.test(hash))return;
  event.preventDefault();
  if(location.hash!==hash)location.hash=hash;
 });
 addEventListener('hashchange',report);
 addEventListener('load',report,{once:true});
})();''';
    final child = source
        .replaceFirst(
          '<head>',
          '<head><meta http-equiv="Content-Security-Policy" content="default-src \'none\'; script-src \'unsafe-inline\'; style-src \'unsafe-inline\'; img-src data:; connect-src \'none\'; object-src \'none\'; frame-src \'none\'; base-uri \'none\'; form-action \'none\'">',
        )
        .replaceFirst(marker, '<script>window.__PAW_DSH_BOOT__=$config;$pawWorkbenchAdapter$childRoute</script>\n$marker');
    final childJson = _scriptValue(child);
    final readsJson = _scriptValue(caps.toList());
    final writesJson = _scriptValue(writesCaps.toList());
    // Only the parent can see the channel nonce. The pinned page is in an
    // opaque sandbox without network, same-origin access, popups or forms.
    final wrapper =
        '''<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; frame-src 'self' about:; connect-src 'none'; base-uri 'none'; form-action 'none'; object-src 'none'">
<style>html,body{margin:0;width:100%;height:100%;overflow:hidden}iframe{display:block;border:0;width:100%;height:100%}</style></head>
<body><iframe id="paw" sandbox="allow-scripts allow-same-origin" title="PAW"></iframe><script>
(()=>{'use strict';
const nonce="$n",reads=new Set($readsJson),writes=new Set($writesJson),frame=document.getElementById('paw'),pending=new Map();let last=0;
const replyType=op=>op==='read'?'paw-dsh-read-reply-v1':op==='write'?'paw-dsh-write-reply-v1':'paw-dsh-discuss-reply-v1';
window.__pawNativeReply=r=>{if(!r||r.nonce!==nonce||!Number.isSafeInteger(r.id))return;const op=pending.get(r.id);if(!op)return;pending.delete(r.id);frame.contentWindow.postMessage({type:replyType(op),id:r.id,ok:r.ok===true,payload:r.payload,code:r.code,message:r.message,unknown:r.unknown===true},'*');};
window.__pawRoute=hash=>{if(typeof hash!=='string'||!/^#\\/[A-Za-z0-9_./?=&%#-]{1,300}\$/.test(hash))return;try{frame.contentWindow.postMessage({type:'paw-dsh-route-v1',hash},'*');}catch{}};
const send=obj=>{try{window.PawHostNative.postMessage(JSON.stringify({nonce,...obj}));}catch{}};
window.addEventListener('message',e=>{
 const m=e.data;if(e.source!==frame.contentWindow||e.origin!=='null'||!m||typeof m.type!=='string')return;
 if(m.type==='paw-dsh-route-changed-v1'){
  if(typeof m.hash==='string'&&/^#\\/[A-Za-z0-9_./?=&%#-]{0,300}\$/.test(m.hash))send({op:'route',hash:m.hash});
  return;
 }
 if(m.type==='paw-dsh-storage-v1'){
  if(m.storage!=='local'&&m.storage!=='session')return;
  if(!['set','remove','clear'].includes(m.op))return;
  const key=typeof m.key==='string'?m.key:'',value=typeof m.value==='string'?m.value:null;
  if(key.length>512||(value!==null&&value.length>65536))return;
  send({op:'storage',storage:m.storage,storageOp:m.op,key,value});
  return;
 }
 if(m.type!=='paw-dsh-read-v1'&&m.type!=='paw-dsh-write-v1'&&m.type!=='paw-dsh-discuss-v1')return;
 if(!Number.isSafeInteger(m.id)||m.id<=last||pending.size>=8)return;
 if(m.type==='paw-dsh-discuss-v1'){
  const text=typeof m.text==='string'?m.text:'',pin=typeof m.pin==='string'?m.pin:null;
  if(!text||text.length>4000||(pin!==null&&pin.length>4000))return;
  last=m.id;pending.set(m.id,'discuss');send({id:m.id,op:'discuss',text,pin});return;
 }
 const write=m.type==='paw-dsh-write-v1',allowed=write?writes:reads;
 const args=m.args;if(typeof m.action!=='string'||!allowed.has(m.action)||!args||typeof args!=='object'||Array.isArray(args))return;
 const wire=JSON.stringify(args);if(new TextEncoder().encode(wire).length>512*1024)return;
 last=m.id;pending.set(m.id,write?'write':'read');send({id:m.id,op:write?'write':'read',action:m.action,args});
});
frame.srcdoc=$childJson;
})();</script></body></html>''';
    return PawNativeDocument._(wrapper, n, caps, writesCaps);
  }

  /// No URL, method, tool name, script or credential is accepted from a page.
  PawNativeRequest? accept(String message) {
    if (_closed || message.length > _maxWire || utf8.encode(message).length > _maxWire) return null;
    try {
      final m = jsonDecode(message);
      if (m is! Map<String, Object?> || m['nonce'] != nonce) return null;
      final op = m['op'];
      if (op == 'route') {
        final hash = m['hash'];
        if (m.length != 3 || hash is! String || !isPawWorkbenchRoute(hash)) return null;
        return PawNativeRequest.route(hash);
      }
      if (op == 'storage') {
        final storage = m['storage'];
        final storageOp = m['storageOp'];
        final key = m['key'];
        final value = m['value'];
        if (m.length != 6 ||
            (storage != 'local' && storage != 'session') ||
            !const {'set', 'remove', 'clear'}.contains(storageOp) ||
            key is! String ||
            key.length > _maxStorageKey ||
            (value != null && (value is! String || value.length > _maxStorageValue))) {
          return null;
        }
        return PawNativeRequest.storage(storage as String, storageOp as String, key, value as String?);
      }
      final id = m['id'];
      if (id is! int || id <= _lastId || _pending.length >= 8) return null;
      if (op == 'read' || op == 'write') {
        final action = m['action'];
        final args = m['args'];
        final allowed = op == 'write' ? writeActions : readActions;
        if (m.length != 5 || action is! String || !allowed.contains(action) || args is! Map<String, Object?>) return null;
        _lastId = id;
        _pending.add(id);
        return op == 'read' ? PawNativeRequest.read(id, action, args) : PawNativeRequest.write(id, action, args);
      }
      if (op == 'discuss') {
        final text = m['text'];
        final pin = m['pin'];
        if (m.length != 5 ||
            text is! String ||
            text.isEmpty ||
            text.length > _maxText ||
            (pin != null && (pin is! String || pin.length > _maxText))) {
          return null;
        }
        _lastId = id;
        _pending.add(id);
        return PawNativeRequest.discuss(id, text, pin as String?);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  String? reply(int id, {Map<String, Object?>? payload, String? code, String? message, bool unknown = false}) {
    if (_closed || !_pending.remove(id)) return null;
    final error = code != null && RegExp(r'^(PAW|DSH)_[A-Z_]+$').hasMatch(code) ? code : 'DSH_ORIGINAL_CALL_FAILED';
    final reply = <String, Object?>{'nonce': nonce, 'id': id, 'ok': payload != null};
    if (payload != null) {
      reply['payload'] = payload;
    } else {
      reply['code'] = error;
      if (message != null && message.isNotEmpty) reply['message'] = message.length > 500 ? message.substring(0, 500) : message;
    }
    if (unknown) reply['unknown'] = true;
    return 'window.__pawNativeReply?.(${_scriptValue(reply)});';
  }

  String route(String hash) => 'window.__pawRoute?.(${_scriptValue(hash)});';

  void close() {
    _closed = true;
    _pending.clear();
  }
}
