import ActivityKit
import Flutter
import UIKit

/// The pet's live activity on the lock screen and in the Dynamic Island: the LivePush
/// Android turns into a promoted notification (lib/state/live_activity_state.dart),
/// drawn by CompanionWidget/LiveActivityWidget.swift. Reached through `dsh/notify`.
///
/// - One activity, following the pet's conversation. iOS lets an app start one only
///   while it is in front, so one that couldn't start waits for the app to come back.
/// - Swiped away, it stays away until nothing runs or another conversation takes over.
/// - While the app runs it renews its stale date every minute; once iOS suspends the app
///   the card says it has stopped updating, rather than a clock that may be wrong.
/// - A run that ends in the background keeps its card up to 20 seconds for its result,
///   which arrives a moment after the run leaves the list.
/// - A finished turn stays on the lock screen for a while and goes when the app is opened.
final class IOSLiveActivity {
  static let shared = IOSLiveActivity()

  /// `dsh/notify`, which Dart answers 停止 on.
  weak var channel: FlutterMethodChannel?
  private var engine: AnyObject?

  private init() {
    if #available(iOS 17.0, *) {
      DSHLiveStopIntent.handler = { host, session in
        await IOSLiveActivity.shared.stop(host: host, session: session)
      }
    }
  }

  /// Called at launch, before an engine: 停止 can bring the app up in the background.
  func prepare() {}

  func status() -> [String: Any] {
    guard #available(iOS 16.2, *),
      UIDevice.current.userInterfaceIdiom == .phone || ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 17, minorVersion: 0, patchVersion: 0))
    else { return ["supported": false, "allowed": false, "settings": false] }
    return ["supported": true, "allowed": ActivityAuthorizationInfo().areActivitiesEnabled, "settings": true]
  }

  /// G3-B3 (P8): the privacy mask switch for the lock screen / Dynamic
  /// Island, default true (hidden). Masked content carries only the masked
  /// title and the status — never amounts, positions or the chat body. A
  /// push with an explicit `privacyMask` (the in-app setting) decides for
  /// that update; otherwise the persisted preference holds, and its
  /// default is true.
  static let privacyMaskPreference = "paw.island.privacyMask"

  static func privacyMask(for args: [String: Any]) -> Bool {
    if let explicit = args["privacyMask"] as? Bool { return explicit }
    return UserDefaults.standard.object(forKey: privacyMaskPreference) as? Bool ?? true
  }

  func live(_ args: [String: Any]) {
    guard #available(iOS 16.2, *) else { return }
    current.apply(args)
  }

  /// A tap on the activity (`dshgopaw://live?…`), as the tap on a notification Dart reads.
  static func tap(_ url: URL) -> [AnyHashable: Any]? {
    guard url.scheme == "dshgopaw", url.host == "live",
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
    func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
    guard let session = value("sessionId"), !session.isEmpty, session.count <= 200 else { return nil }
    var tap: [AnyHashable: Any] = ["sessionId": session, "kind": "live"]
    if let host = value("host") { tap["host"] = host }
    if let event = value("eventId") { tap["eventId"] = event }
    return tap
  }

  @available(iOS 16.2, *)
  private var current: LiveActivityEngine {
    if let engine = engine as? LiveActivityEngine { return engine }
    let made = LiveActivityEngine()
    engine = made
    return made
  }

  /// Dart decides, with the floating pet's own checks. Without an answer in ten
  /// seconds (no engine yet, Dart busy) the button simply did nothing.
  private func stop(host: String, session: String) async {
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      DispatchQueue.main.async {
        var finished = false
        let finish = {
          guard !finished else { return }
          finished = true
          done.resume()
        }
        guard let channel = self.channel else { return finish() }
        channel.invokeMethod("liveStop", arguments: ["host": host, "sessionId": session]) { _ in finish() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: finish)
      }
    }
  }
}

@available(iOS 16.2, *)
private final class LiveActivityEngine {
  private typealias State = DSHLiveAttributes.ContentState

  /// The last push with the extras that came with it: a push without them (the
  /// settings page sends one on return) keeps the colours, words and picture.
  private var latest: [String: Any] = [:]
  private var tail: Task<Void, Never>?
  /// The conversation this run of the activity is about, and whether the person
  /// swiped it away; an activity of ours having been there tells the two apart.
  private var episode: String?
  private var dismissed = false
  private var shown = false
  /// The pet's conversation's run: when it started and, once over, when it ended.
  private var run: (session: String, since: Date, until: Date?)?
  private var refresh: Timer?
  /// A run that just ended in the background: its card waits this long for the
  /// result, which comes a moment after the run leaves the list.
  private var hold: Timer?

  init() {
    NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.cameToFront() }
  }

  func apply(_ args: [String: Any]) {
    let push = ["enabled", "packId", "activity"]
    for key in push { latest[key] = args[key] }
    for (key, value) in args where !push.contains(key) && key != "art" { latest[key] = value }
    let art = (args["art"] as? FlutterStandardTypedData)?.data
    let snapshot = latest
    enqueue { await $0.render(snapshot, art: art) }
  }

  private func enqueue(_ work: @escaping @MainActor (LiveActivityEngine) async -> Void) {
    let previous = tail
    tail = Task { @MainActor in
      await previous?.value
      await work(self)
    }
  }

  @MainActor
  private func render(_ args: [String: Any], art: Data?, mayHold: Bool = true) async {
    let all = Activity<DSHLiveAttributes>.activities
    let live = all.filter { $0.activityState == .active || $0.activityState == .stale }
    let enabled = args["enabled"] as? Bool == true
    guard enabled, let state = content(args) else {
      // The last run left the list and its 做完了 / 出错了 is still on the way. iOS
      // won't start a new card from the background, so this one waits for it.
      if enabled, mayHold, UIApplication.shared.applicationState != .active,
        live.contains(where: { $0.content.state.running }) {
        holdForResult()
        return
      }
      await finish(all)
      return
    }
    hold?.invalidate()
    hold = nil
    if let art, let key = state.art { LiveArtStore.save(key: key, png: art) }
    if let activity = live.first {
      for extra in live.dropFirst() { await extra.end(nil, dismissalPolicy: .immediate) }
      episode = state.session
      keepFresh(state)
      if !state.running && UIApplication.shared.applicationState != .active {
        // The turn is over: end it now with its 15 minutes, while the app still runs
        // to say so. Suspended before the next push, it would otherwise stay up for hours.
        await activity.end(ActivityContent(state: state, staleDate: nil),
          dismissalPolicy: .after(Date().addingTimeInterval(15 * 60)))
        shown = false
      } else {
        await activity.update(ActivityContent(state: state, staleDate: staleDate(state)))
        shown = true
      }
      return
    }
    // A turn that is over doesn't start a card, or replace the one it left on the lock screen.
    guard state.running else { return }
    // Ours, and gone without us ending it: swiped away (or iOS's eight hours were up).
    if shown {
      shown = false
      dismissed = true
    }
    if state.session != episode {
      episode = state.session
      dismissed = false
    }
    guard !dismissed else { return }
    // Only in front; one that can't start now does when the app comes back (cameToFront).
    // Until then a finished turn's card stays where it is.
    guard UIApplication.shared.applicationState == .active else { return }
    // That card goes first: one DSH card at a time.
    for old in all { await old.end(nil, dismissalPolicy: .immediate) }
    do {
      _ = try Activity.request(attributes: DSHLiveAttributes(),
        content: ActivityContent(state: state, staleDate: staleDate(state)), pushType: nil)
      shown = true
      keepFresh(state)
    } catch {
      // Off in Settings, or too many activities.
      NSLog("dsh live activity: not started (%@)", String(describing: error))
    }
  }

  @MainActor
  private func holdForResult() {
    guard hold == nil else { return }
    hold = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] timer in
      self?.enqueue { engine in
        // Cancelled after it fired (a newer run came in while this waited in the queue).
        guard engine.hold === timer else { return }
        engine.hold = nil
        await engine.render(engine.latest, art: nil, mayHold: false)
      }
    }
  }

  /// Nothing to show: a finished turn's card stays on the lock screen for a while
  /// (unless the person is looking at the app), anything else goes now. That includes
  /// a card an earlier run of the app left there, which no foreground event will clear.
  @MainActor
  private func finish(_ all: [Activity<DSHLiveAttributes>]) async {
    episode = nil
    dismissed = false
    shown = false
    run = nil
    refresh?.invalidate()
    refresh = nil
    hold?.invalidate()
    hold = nil
    let away = UIApplication.shared.applicationState != .active
    for activity in all {
      switch activity.activityState {
      case .active, .stale:
        let last = activity.content.state
        let keep = away && !last.running
        await activity.end(ActivityContent(state: last, staleDate: nil),
          dismissalPolicy: keep ? .after(Date().addingTimeInterval(15 * 60)) : .immediate)
      case .ended where !away:
        await activity.end(nil, dismissalPolicy: .immediate)
      default:
        break
      }
    }
  }

  private func cameToFront() {
    enqueue { engine in
      // The person is back: a finished turn's card has done its job.
      for activity in Activity<DSHLiveAttributes>.activities where activity.activityState == .ended {
        await activity.end(nil, dismissalPolicy: .immediate)
      }
      // Whatever waited for the front settles now: a card that couldn't start, one
      // held for a result, one whose app was suspended mid-run.
      await engine.render(engine.latest, art: nil)
    }
  }

  /// Renews the stale date while the app runs: iOS marks the card stale only once
  /// the app has been suspended for a couple of minutes.
  @MainActor
  private func keepFresh(_ state: State) {
    guard state.running else {
      refresh?.invalidate()
      refresh = nil
      return
    }
    guard refresh == nil else { return }
    refresh = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
      self?.enqueue { engine in
        for activity in Activity<DSHLiveAttributes>.activities
        where activity.activityState == .active || activity.activityState == .stale {
          let state = activity.content.state
          guard state.running else { continue }
          await activity.update(ActivityContent(state: state, staleDate: engine.staleDate(state)))
        }
      }
    }
  }

  private func staleDate(_ state: State) -> Date? {
    state.running ? Date().addingTimeInterval(150) : nil
  }

  /// The content state for a push; nil when there is nothing (or nothing usable) to show.
  private func content(_ args: [String: Any]) -> State? {
    guard let activity = args["activity"] as? [String: Any],
      let kind = activity["kind"] as? String, ["running", "waiting", "done", "failed"].contains(kind),
      let session = activity["sessionId"] as? String, !session.isEmpty, session.count <= 200,
      let host = activity["host"] as? String, host.count <= 512 else { return nil }
    func text(_ value: Any?, _ limit: Int) -> String { String((value as? String ?? "").prefix(limit)) }
    func color(_ value: Any?) -> UInt32? { (value as? NSNumber).map { UInt32(truncatingIfNeeded: $0.int64Value) } }
    let labels = args["labels"] as? [String: Any] ?? [:]
    let started = (activity["sinceMs"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
    // How long it took, from the start it showed while running (the reducer has none once done).
    var since = started, until: Date?
    if kind == "done" || kind == "failed" {
      if let known = run, known.session == session {
        let end = known.until ?? max(Date(), known.since)
        run = (session, known.since, end)
        since = known.since
        until = end
      }
    } else if let started {
      run = (session, started, nil)
    }
    let event = (activity["eventId"] as? String).flatMap { $0.isEmpty || $0.count > 200 ? nil : $0 }
    let art = args["packId"] is String ? (args["artKey"] as? String).flatMap { $0.count <= 200 ? $0 : nil } : nil
    let chip = text(activity["chip"], 24)
    // G3-B3 (P8): this is the single funnel — every content update passes
    // the mask before ActivityKit sees it. Masked = title + status only,
    // so amounts, positions and the chat body can never reach the island
    // or the lock screen. publicText is Dart's status-only line, written
    // for exactly this surface.
    let masked = IOSLiveActivity.privacyMask(for: args)
    let shownText: String
    if masked {
      let publicStatus = text(activity["publicText"], 120)
      shownText = publicStatus.isEmpty ? chip : publicStatus
      PAWIslandTrace.mark("privacy_mask_on")
    } else {
      shownText = text(activity["text"], 120)
      PAWIslandTrace.mark("privacy_mask_off")
    }
    return State(kind: kind, mood: text(activity["mood"], 24), title: text(activity["title"], 80),
      text: shownText, chip: chip, since: since, until: until,
      host: host, session: session, event: event, art: art, pixelArt: args["artPixel"] as? Bool ?? false,
      tint: color(args["tint"]) ?? 0xFF6F8FB3, tintDark: color(args["tintDark"]) ?? 0xFF9DB8D9,
      canStop: args["canStop"] as? Bool ?? false,
      stopLabel: text(labels["stop"], 16).isEmpty ? "Stop" : text(labels["stop"], 16),
      staleLabel: text(labels["stale"], 60).isEmpty ? "Not updating" : text(labels["stale"], 60),
      privacyMasked: masked)
  }
}


/// Small local-only receipt: never records URLs, prompts, credentials or account data.
enum PAWIslandTrace {
  private static let lock = NSLock()
  static func mark(_ event: String) {
    lock.lock()
    defer { lock.unlock() }
    let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
    let url = dir.appendingPathComponent("paw-island-diagnostics.log")
    let previous = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(event)"
    let lines = (previous.split(separator: "\n").map(String.init) + [line]).suffix(40)
    try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
  }
}

/// Separate from the DSH pet activity. The user explicitly requested PAW
/// availability; restore it only when the app is active, never by bypassing
/// iOS lifetime or display rules. The in-app control can turn it off.
/// The entry may show a recent public ETH quote with its venue.
@available(iOS 16.2, *)
enum PAWAgentLiveActivity {
  private static let preference = "paw.island.enabled"
  /// The phone's own market connection; one socket feeds every card update.
  private static let feed = MarketQuoteFeed()

  @MainActor
  static func ensure() -> String {
    guard UserDefaults.standard.object(forKey: preference) as? Bool ?? true else {
      PAWIslandTrace.mark("activity_opted_out")
      return "ended"
    }
    guard ActivityAuthorizationInfo().areActivitiesEnabled else {
      PAWIslandTrace.mark("activity_system_disabled")
      return "disabled"
    }
    if Activity<PAWAgentLiveAttributes>.activities.contains(where: {
      $0.activityState == .active || $0.activityState == .stale
    }) {
      PAWIslandTrace.mark("activity_present")
      startFeed()
      return "started"
    }
    do {
      _ = try Activity.request(
        attributes: PAWAgentLiveAttributes(),
        content: ActivityContent(state: .init(startedAt: Date()), staleDate: nil),
        pushType: nil
      )
      PAWIslandTrace.mark("activity_created")
      startFeed()
      return "started"
    } catch {
      // The error type is sufficient for diagnosis without capturing user data.
      PAWIslandTrace.mark("activity_failed_\((error as NSError).code)")
      return "failed"
    }
  }

  @MainActor
  static func toggle() async -> String {
    let active = Activity<PAWAgentLiveAttributes>.activities.filter {
      $0.activityState == .active || $0.activityState == .stale
    }
    if !active.isEmpty {
      UserDefaults.standard.set(false, forKey: preference)
      feed.stop()
      feed.onQuote = nil
      for activity in active {
        await activity.end(nil, dismissalPolicy: .immediate)
      }
      PAWIslandTrace.mark("activity_user_ended")
      return "ended"
    }
    UserDefaults.standard.set(true, forKey: preference)
    return ensure()
  }

  /// The card is already up: the feed only has to keep it right.
  private static func startFeed() {
    guard feed.onQuote == nil else { return }
    feed.onQuote = { quote in update(quote) }
    feed.start()
  }

  /// Every live card gets the same quote: the card is one per app, but a card
  /// left over from another scene may still be on screen.
  private static func update(_ quote: MarketQuoteFeed.Quote) {
    let activities = Activity<PAWAgentLiveAttributes>.activities.filter {
      $0.activityState == .active || $0.activityState == .stale
    }
    guard !activities.isEmpty else {
      // Swiped away: nothing to paint, and no reason to keep the socket open.
      // The next activation asks again (ensure) and starts a fresh one.
      feed.stop()
      feed.onQuote = nil
      return
    }
    // The quote's own lifetime as the stale date: once the app stops updating,
    // iOS drops the price from the card instead of leaving a frozen number.
    let staleDate = quote.at.addingTimeInterval(PAWAgentLiveAttributes.ContentState.quoteLifetime)
    for activity in activities {
      let state = PAWAgentLiveAttributes.ContentState(
        startedAt: activity.content.state.startedAt,
        price: quote.price,
        changePct: quote.changePct,
        at: quote.at,
        venue: MarketQuoteFeed.Quote.venue
      )
      Task { await activity.update(ActivityContent(state: state, staleDate: staleDate)) }
    }
  }
}

// MARK: - The ETH perpetual's feed

/// The phone's own market connection: Hyperliquid's public websocket, ETH
/// perp. No key, no account, nothing to sign — a market price is public, and
/// the card names the venue so nobody mistakes it for another exchange's quote.
///
/// Two subscriptions, each doing what it is good at: `bbo` ticks with the book
/// (about ten a second) and gives the price; `activeAssetCtx` speaks every few
/// seconds and carries the mark price and the price 24 hours ago, which the
/// change is measured from. The card is repainted at most once a second — one
/// repaint per tick would be throttled by iOS and would only make the number
/// unreadable.
///
/// It reconnects by itself: a phone's network comes and goes, and the card
/// must not stay frozen at whatever it last heard.
@available(iOS 16.2, *)
final class MarketQuoteFeed {
  struct Quote: Equatable {
    /// The book's middle, or the mark price while the book is quiet.
    var price: Double
    /// Price 24 hours ago; the change is measured from it.
    var prevDay: Double
    var at: Date

    /// Percent, from the price shown to the price 24 hours ago.
    var changePct: Double { prevDay > 0 ? (price - prevDay) / prevDay * 100 : 0 }

    /// ETH on the venue's perpetual, USD-margined: one pair, named once.
    static let symbol = "ETH"
    static let venue = "HL"
  }

  /// The card is repainted at most this often, whatever the socket says.
  private static let paintInterval: TimeInterval = 1
  /// No message for this long means the socket is dead, even if it looks open.
  private static let silence: TimeInterval = 25
  private static let endpoint = URL(string: "wss://api.hyperliquid.xyz/ws")!

  var onQuote: ((Quote) -> Void)?

  private let session: URLSession = .shared
  private var socket: URLSessionWebSocketTask?
  private var watchdog: Timer?
  private var paint: Timer?
  private var attempt = 0
  private var stopped = true
  private var pendingReconnect: DispatchWorkItem?
  /// The book's two sides; the price shown is their middle.
  private var bid = 0.0
  private var ask = 0.0
  private var mark = 0.0
  private var bookAt = Date.distantPast
  private var markAt = Date.distantPast
  private var prevDay = 0.0
  private var lastMessage = Date.distantPast
  private var lastPing = Date.distantPast
  private var lastPaint = Date.distantPast
  /// One line in the log when the first quote arrives, and one per failure:
  /// enough to tell 「the socket never connected」 from 「the card was not up」.
  private var logged = false

  private var quote: Quote? {
    let now = Date()
    let lifetime = PAWAgentLiveAttributes.ContentState.quoteLifetime
    let bookFresh = now.timeIntervalSince(bookAt) <= lifetime
    let selectedPrice = bookFresh && bid > 0 && ask > 0 ? (bid + ask) / 2 : mark
    let selectedTime = bookFresh && bid > 0 && ask > 0 ? bookAt : markAt
    guard selectedPrice.isFinite, selectedPrice > 0, prevDay.isFinite, prevDay > 0,
      now.timeIntervalSince(selectedTime) <= lifetime else { return nil }
    return Quote(price: selectedPrice, prevDay: prevDay, at: selectedTime)
  }

  /// Main thread only, like the background protection: all state lives here.
  func start() {
    precondition(Thread.isMainThread)
    guard stopped else { return }
    stopped = false
    connect()
  }

  func stop() {
    precondition(Thread.isMainThread)
    stopped = true
    pendingReconnect?.cancel()
    pendingReconnect = nil
    watchdog?.invalidate()
    watchdog = nil
    paint?.invalidate()
    paint = nil
    socket?.cancel(with: .goingAway, reason: nil)
    socket = nil
  }

  private func connect() {
    pendingReconnect = nil
    bid = 0
    ask = 0
    mark = 0
    prevDay = 0
    bookAt = .distantPast
    markAt = .distantPast
    lastMessage = Date()
    NSLog("dsh market feed: connecting")
    let socket = session.webSocketTask(with: Self.endpoint)
    self.socket = socket
    socket.resume()
    attempt += 1
    subscribe(socket, ["type": "bbo", "coin": Quote.symbol])
    subscribe(socket, ["type": "activeAssetCtx", "coin": Quote.symbol])
    receive(socket)
    armWatchdog()
  }

  private func subscribe(_ socket: URLSessionWebSocketTask, _ subscription: [String: Any]) {
    let message: [String: Any] = ["method": "subscribe", "subscription": subscription]
    guard let data = try? JSONSerialization.data(withJSONObject: message),
      let text = String(data: data, encoding: .utf8) else { return }
    socket.send(.string(text)) { _ in }
  }

  /// One outstanding receive at a time, renewed as each message arrives.
  private func receive(_ socket: URLSessionWebSocketTask) {
    socket.receive { [weak self, weak socket] result in
      DispatchQueue.main.async {
        guard let self, let socket, self.socket === socket else { return }
        switch result {
        case .success(let message):
          self.lastMessage = Date()
          switch message {
          case .string(let text): self.handle(text)
          case .data(let data):
            if let text = String(data: data, encoding: .utf8) { self.handle(text) }
          default: break
          }
          self.receive(socket)
        case .failure(let error):
          NSLog("dsh market feed: receive failed %@", error.localizedDescription)
          self.reconnect()
        }
      }
    }
  }

  private func handle(_ text: String) {
    guard let data = text.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data),
      let root = object as? [String: Any],
      let channel = root["channel"] as? String,
      let payload = root["data"] as? [String: Any] else { return }
    switch channel {
    case "bbo":
      guard payload["coin"] as? String == Quote.symbol,
        let book = payload["bbo"] as? [[String: Any]], book.count >= 2,
        let bid = Self.number(book[0]["px"]), let ask = Self.number(book[1]["px"])
      else { return }
      self.bid = bid
      self.ask = ask
      self.bookAt = Date()
      if !logged {
        logged = true
        NSLog("dsh market feed: ETH %.2f", (bid + ask) / 2)
      }
      schedulePaint()
    case "activeAssetCtx":
      guard payload["coin"] as? String == Quote.symbol,
        let ctx = payload["ctx"] as? [String: Any] else { return }
      if let value = Self.number(ctx["markPx"]) {
        mark = value
        markAt = Date()
      }
      prevDay = Self.number(ctx["prevDayPx"]) ?? prevDay
      schedulePaint()
    case "subscriptionResponse":
      attempt = 0
    case "error":
      reconnect()
    default:
      break
    }
  }

  /// The venue sends its numbers as strings, and a field it omits stays as it
  /// was: never zero a quote out because one message was thin.
  private static func number(_ value: Any?) -> Double? {
    if let number = value as? NSNumber { return number.doubleValue }
    if let text = value as? String { return Double(text) }
    return nil
  }

  private func schedulePaint() {
    let elapsed = Date().timeIntervalSince(lastPaint)
    if elapsed >= Self.paintInterval {
      paintNow()
      return
    }
    guard paint == nil else { return }
    paint = Timer.scheduledTimer(withTimeInterval: Self.paintInterval - elapsed, repeats: false) { [weak self] _ in
      DispatchQueue.main.async {
        guard let self else { return }
        self.paint = nil
        self.paintNow()
      }
    }
  }

  private func paintNow() {
    guard !stopped, let quote else { return }
    lastPaint = Date()
    onQuote?(quote)
  }

  private func armWatchdog() {
    watchdog?.invalidate()
    watchdog = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
      DispatchQueue.main.async {
        guard let self, !self.stopped else { return }
        let now = Date()
        guard now.timeIntervalSince(self.lastMessage) <= Self.silence else {
          self.reconnect()
          return
        }
        guard now.timeIntervalSince(self.lastPing) >= 15 else { return }
        self.lastPing = now
        self.socket?.sendPing { _ in }
      }
    }
  }

  private func reconnect() {
    guard !stopped, pendingReconnect == nil else { return }
    paint?.invalidate()
    paint = nil
    watchdog?.invalidate()
    watchdog = nil
    socket?.cancel(with: .goingAway, reason: nil)
    socket = nil
    // 2, 4, 8 … capped at 30 s: a phone that lost signal must not spin.
    let delay = min(30, pow(2, Double(min(attempt, 5))))
    let reconnect = DispatchWorkItem { [weak self] in
      guard let self, !self.stopped else { return }
      self.connect()
    }
    pendingReconnect = reconnect
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: reconnect)
  }
}
