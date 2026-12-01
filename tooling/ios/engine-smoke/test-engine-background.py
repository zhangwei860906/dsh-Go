#!/usr/bin/env python3
"""Run production EngineLifecycle against a synthetic loopback HTTP peer on macOS.

Exercises actual host messages/acknowledgements, not a second boolean model.
Does not start PiP, a phone task, or a real user engine.
"""
import json
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

if sys.platform != 'darwin':
    raise SystemExit('Requires the macOS Foundation/Swift toolchain')
root = Path(__file__).resolve().parents[3]
source = (root / 'app/ios/Runner/EngineChannel.swift').read_text()
production = source[source.index('private final class EngineLifecycle:'):source.index('/// dsh/runtime:')]
posts = {}


class Peer(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        self.send_response(303)
        self.send_header('Set-Cookie', 'dsh-auth-test=synthetic')
        self.end_headers()

    def do_POST(self):
        value = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert self.headers['Cookie'] == 'dsh-auth-test=synthetic'
        assert self.path == '/dsh-go/v1/lifecycle'
        posts[value['revision']] = value
        # The bridge normalizes foreground observations to no background grant.
        host = {**value, 'computePermission': (
            'granted' if not value['foreground'] and value['computePermission'] == 'granted' else 'denied')}
        response = json.dumps({
            'v': 1, 'observationRevision': value['revision'], 'host': host,
            'nativeHost': {'available': 1, 'clockFailed': 0},
            'closed': False, 'blocked': False,
        }).encode()
        self.send_response(200)
        self.send_header('Content-Length', str(len(response)))
        self.end_headers()
        self.wfile.write(response)


class SlowPeer(Peer):
    def do_GET(self):
        # The port is listening; the HTTP response misses URLSession's deadline.
        time.sleep(6)
        try:
            super().do_GET()
        except (BrokenPipeError, ConnectionResetError):
            pass


fixture = r'''
@main struct BackgroundFixture {
  static func main() throws {
    let queue = DispatchQueue(label: "engine-background-fixture")
    var restarts = 0
    var timeoutCount = 0
    var refusalCount = 0
    var lifecycle: EngineLifecycle!
    lifecycle = EngineLifecycle(
      queue: queue, updateNative: { _, _ in },
      changed: {
        let error = lifecycle.status()["error"] as? String
        if error == "ios_lifecycle_unavailable" { timeoutCount += 1 }
        if error == "ios_lifecycle_listener_unreachable" { refusalCount += 1 }
      },
      lostServer: {
        restarts += 1
        lifecycle.runtime(baseUrl: nil, token: nil)
      })
    func wait(_ name: String, seconds: Double, until: () -> Bool) throws {
      let deadline = Date().addingTimeInterval(seconds)
      while Date() < deadline {
        if queue.sync(execute: until) { return }
        Thread.sleep(forTimeInterval: 0.01)
      }
      throw NSError(domain: name, code: 1)
    }
    func phase(_ name: String, _ change: () -> Void) throws {
      queue.sync(execute: change)
      let deadline = Date().addingTimeInterval(5)
      while Date() < deadline {
        let state = queue.sync { lifecycle.status() }
        if let revision = state["revision"] as? Int,
           state["acknowledgedRevision"] as? Int == revision {
          let data = try JSONSerialization.data(withJSONObject: ["name": name, "revision": revision])
          print(String(decoding: data, as: UTF8.self))
          return
        }
        Thread.sleep(forTimeInterval: 0.01)
      }
      throw NSError(domain: "background-fixture", code: 1)
    }
    try phase("background-idle") { lifecycle.runtime(baseUrl: CommandLine.arguments[1], token: "synthetic") }
    try phase("pip") { lifecycle.observe(pictureInPicture: true) }
    try phase("both") { lifecycle.observe(continued: true) }
    try phase("continued-survives-pip-stop") { lifecycle.observe(pictureInPicture: false) }
    try phase("both-again") { lifecycle.observe(pictureInPicture: true) }
    try phase("pip-survives-continued-stop") { lifecycle.observe(continued: false) }
    try phase("neither") { lifecycle.observe(pictureInPicture: false) }
    try phase("audio") { lifecycle.observe(backgroundAudio: true, backgroundLocation: false) }
    try phase("audio-and-location") { lifecycle.observe(backgroundAudio: true, backgroundLocation: true) }
    try phase("location-survives-audio-stop") { lifecycle.observe(backgroundAudio: false, backgroundLocation: true) }
    try phase("enhanced-off") { lifecycle.observe(backgroundAudio: false, backgroundLocation: false) }
    try phase("audio-and-pip") {
      lifecycle.observe(backgroundAudio: true, backgroundLocation: false)
      lifecycle.observe(pictureInPicture: true)
    }
    try phase("pip-survives-audio-stop") { lifecycle.observe(backgroundAudio: false, backgroundLocation: false) }
    try phase("audio-and-pip-again") { lifecycle.observe(backgroundAudio: true, backgroundLocation: false) }
    try phase("audio-survives-pip-stop") { lifecycle.observe(pictureInPicture: false) }
    try phase("audio-and-continued") { lifecycle.observe(continued: true) }
    try phase("continued-survives-audio-stop") { lifecycle.observe(backgroundAudio: false, backgroundLocation: false) }
    try phase("location-and-continued") { lifecycle.observe(backgroundAudio: false, backgroundLocation: true) }
    try phase("location-survives-continued-stop") { lifecycle.observe(continued: false) }
    try phase("all-off") { lifecycle.observe(backgroundAudio: false, backgroundLocation: false) }
    try phase("foreground") { lifecycle.observe(foreground: true) }
    try phase("background-again") { lifecycle.observe(foreground: false) }

    let slow = CommandLine.arguments[2]
    let unavailable = CommandLine.arguments[3]
    queue.sync {
      lifecycle.observe(foreground: true)
      lifecycle.runtime(baseUrl: slow, token: "slow")
    }
    try wait("slow-listener", seconds: 14) { timeoutCount >= 2 || restarts > 0 }
    precondition(queue.sync { restarts == 0 }, "a slow listener was restarted")

    queue.sync { lifecycle.runtime(baseUrl: unavailable, token: "first-failure") }
    try wait("refused-listener", seconds: 6) { restarts == 1 }
    let observed = queue.sync { refusalCount }
    queue.sync { lifecycle.runtime(baseUrl: unavailable, token: "failed-restart") }
    try wait("failed-restart", seconds: 6) { refusalCount >= observed + 2 || restarts > 1 }
    precondition(queue.sync { restarts == 1 }, "recovery looped without a healthy ACK")

    try phase("healthy-after-loss") { lifecycle.runtime(baseUrl: CommandLine.arguments[1], token: "healthy") }
    queue.sync { lifecycle.runtime(baseUrl: unavailable, token: "second-failure") }
    try wait("new-outage", seconds: 6) { restarts == 2 }

  }
}
'''

server = ThreadingHTTPServer(('127.0.0.1', 0), Peer)
slow = ThreadingHTTPServer(('127.0.0.1', 0), SlowPeer)
for listener in (server, slow):
    threading.Thread(target=listener.serve_forever, daemon=True).start()
with socket.socket() as unserved:
    unserved.bind(('127.0.0.1', 0))
    refused_port = unserved.getsockname()[1]
try:
    with tempfile.TemporaryDirectory(prefix='dsh-engine-background-') as temporary:
        temporary = Path(temporary)
        swift = temporary / 'check.swift'
        executable = temporary / 'check'
        swift.write_text('import Foundation\n' + production + fixture)
        subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', str(swift), '-o', str(executable)], check=True)
        run = subprocess.run([
            str(executable), f'http://127.0.0.1:{server.server_port}',
            f'http://127.0.0.1:{slow.server_port}', f'http://127.0.0.1:{refused_port}',
        ], check=True, text=True, capture_output=True, timeout=60)
    seen = [json.loads(line) for line in run.stdout.splitlines()]
    assert len(seen) == 23, 'all source transitions must be acknowledged'
    granted = {
        'pip', 'both', 'continued-survives-pip-stop', 'both-again', 'pip-survives-continued-stop',
        'audio', 'audio-and-location', 'location-survives-audio-stop', 'audio-and-pip',
        'pip-survives-audio-stop', 'audio-and-pip-again', 'audio-survives-pip-stop',
        'audio-and-continued', 'continued-survives-audio-stop', 'location-and-continued',
        'location-survives-continued-stop',
    }
    for step in seen:
        post = posts[step['revision']]
        allowed = step['name'] in granted
        assert post['computePermission'] == ('granted' if allowed else 'denied'), step['name']
        assert post['foreground'] == (step['name'] in {'foreground', 'healthy-after-loss'}), step['name']
        assert post['operation'] == 'host'
    print('PASS: 23 lifecycle observations acknowledged; timeout, listener loss and bounded recovery verified')
finally:
    for listener in (server, slow):
        listener.shutdown()
        listener.server_close()
