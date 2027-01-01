import Foundation
import MultipeerConnectivity

#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif

/// Dumb pipe over MultipeerConnectivity: every MC delegate callback becomes
/// one event on the EventChannel, raw and in order. Zero decision logic here
/// — retries, elections and timeouts all live in the tested Dart layer.
///
/// Ported from doodlebugs' DoodlebugsMultipeer.m, preserving its hard-won
/// fixes:
///  - encryptionPreference: .required (.optional broke the TLS handshake
///    between some iOS versions),
///  - didReceiveCertificate MUST call certificateHandler(true),
///  - invitations auto-accepted,
///  - the browser must stay alive while an invite is in flight — the Dart
///    orchestrator honors that via its keepBrowsingUntilConnected flag.
///
/// peerId as seen by Dart == MCPeerID.displayName, which we make unique by
/// appending a short instance id ("alice#1a2b3c4d").
public class MultipeerBackend: NSObject, FlutterPlugin, FlutterStreamHandler {
  /// Set by Dart (ProtocolConstants.multipeerServiceType).
  var serviceType = "mm-direct"

  var methodChannel: FlutterMethodChannel?
  var eventSink: FlutterEventSink?
  /// Events raised before Dart attaches its listener would be lost — queue.
  var pendingEvents: [[String: Any]] = []

  var myPeerID: MCPeerID?
  var session: MCSession?
  var advertiser: MCNearbyServiceAdvertiser?
  var browser: MCNearbyServiceBrowser?
  /// displayName -> live MCPeerID (MCPeerID instances must be reused).
  var knownPeers: [String: MCPeerID] = [:]

  public static func register(with registrar: FlutterPluginRegistrar) {
    #if os(iOS)
    let messenger = registrar.messenger()
    #else
    let messenger = registrar.messenger
    #endif
    let instance = MultipeerBackend()
    let methods = FlutterMethodChannel(
      name: "mm/multipeer", binaryMessenger: messenger)
    let events = FlutterEventChannel(
      name: "mm/multipeer/events", binaryMessenger: messenger)
    instance.methodChannel = methods
    registrar.addMethodCallDelegate(instance, channel: methods)
    events.setStreamHandler(instance)
  }

  // MARK: - Event plumbing

  func emit(_ event: [String: Any]) {
    DispatchQueue.main.async {
      if let sink = self.eventSink {
        sink(event)
      } else {
        self.pendingEvents.append(event)
      }
    }
  }

  public func onListen(withArguments arguments: Any?,
                       eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    eventSink = events
    for event in pendingEvents { events(event) }
    pendingEvents.removeAll()
    return nil
  }

  public func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }

  // MARK: - Methods from Dart

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "initialize":
      let displayName = args["displayName"] as? String ?? "?"
      if let type = args["serviceType"] as? String { serviceType = type }
      let shortId = (args["instanceId"] as? String ?? "").prefix(8)
      initialize(displayName: Self.peerName(displayName, id: String(shortId)))
      result(nil)
    case "startAdvertising":
      startAdvertising(info: args["info"] as? [String: String] ?? [:])
      result(nil)
    case "stopAdvertising":
      advertiser?.stopAdvertisingPeer()
      advertiser = nil
      result(nil)
    case "startBrowsing":
      startBrowsing()
      result(nil)
    case "stopBrowsing":
      browser?.stopBrowsingForPeers()
      browser = nil
      result(nil)
    case "connect":
      connect(peerId: args["peerId"] as? String ?? "")
      result(nil)
    case "disconnect":
      disconnect(peerId: args["peerId"] as? String ?? "")
      result(nil)
    case "sendTo":
      let data = (args["data"] as? FlutterStandardTypedData)?.data ?? Data()
      sendTo(peerId: args["peerId"] as? String ?? "", data: data)
      result(nil)
    case "stopAll":
      stopAll()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// MCPeerID raises an exception over 63 UTF-8 bytes. Only the name may be
  /// shortened: the id behind it is what keeps peers apart.
  static func peerName(_ name: String, id: String) -> String {
    let suffix = "#\(id)"
    var short = name
    while short.utf8.count + suffix.utf8.count > 63 { short.removeLast() }
    return short + suffix
  }

  func initialize(displayName: String) {
    stopAll()
    let peerID = MCPeerID(displayName: displayName)
    myPeerID = peerID
    let session = MCSession(
      peer: peerID, securityIdentity: nil, encryptionPreference: .required)
    session.delegate = self
    self.session = session
    emit(["event": "native", "text": "MC initialized as \(peerID.displayName)"])
  }

  func startAdvertising(info: [String: String]) {
    guard let peerID = myPeerID else { return }
    // discoveryInfo is immutable per advertiser — restart to refresh it.
    advertiser?.stopAdvertisingPeer()
    let advertiser = MCNearbyServiceAdvertiser(
      peer: peerID, discoveryInfo: info, serviceType: serviceType)
    advertiser.delegate = self
    self.advertiser = advertiser
    advertiser.startAdvertisingPeer()
    emit(["event": "native", "text": "MC advertising \(info)"])
  }

  func startBrowsing() {
    guard let peerID = myPeerID else { return }
    if browser != nil { return }
    let browser = MCNearbyServiceBrowser(peer: peerID, serviceType: serviceType)
    browser.delegate = self
    self.browser = browser
    browser.startBrowsingForPeers()
    emit(["event": "native", "text": "MC browsing"])
  }

  func connect(peerId: String) {
    guard let session = session else { return }
    guard let browser = browser else {
      // The orchestrator keeps browsing until connected exactly because the
      // invite is issued through the live browser.
      emit(["event": "error", "operation": "connect",
            "message": "browser not running — cannot invite \(peerId)"])
      return
    }
    guard let peer = knownPeers[peerId] else {
      emit(["event": "error", "operation": "connect",
            "message": "unknown peer \(peerId)"])
      return
    }
    emit(["event": "native", "text": "MC inviting \(peerId)"])
    browser.invitePeer(peer, to: session, withContext: nil, timeout: 10)
  }

  func disconnect(peerId: String) {
    guard let session = session else { return }
    // MCSession has no per-peer disconnect. If the target is our only peer
    // (the client case) drop the session; otherwise (host with several
    // members) we can only wait for the peer to leave on its own.
    let connected = session.connectedPeers.map { $0.displayName }
    if connected == [peerId] {
      session.disconnect()
      emit(["event": "peerDisconnected", "peerId": peerId,
            "reason": "local disconnect"])
    } else if connected.contains(peerId) {
      emit(["event": "native",
            "text": "MC cannot kick \(peerId) (no per-peer disconnect)"])
    }
  }

  func sendTo(peerId: String, data: Data) {
    guard let session = session,
          let peer = session.connectedPeers.first(where: { $0.displayName == peerId })
    else {
      emit(["event": "error", "operation": "send",
            "message": "no session with \(peerId)"])
      return
    }
    do {
      try session.send(data, toPeers: [peer], with: .reliable)
    } catch {
      emit(["event": "error", "operation": "send",
            "message": "\(peerId): \(error.localizedDescription)"])
    }
  }

  func stopAll() {
    advertiser?.stopAdvertisingPeer()
    advertiser = nil
    browser?.stopBrowsingForPeers()
    browser = nil
    session?.disconnect()
    knownPeers.removeAll()
  }
}

// MARK: - MCSessionDelegate

extension MultipeerBackend: MCSessionDelegate {
  public func session(_ session: MCSession, peer peerID: MCPeerID,
                      didChange state: MCSessionState) {
    let name = peerID.displayName
    switch state {
    case .connecting:
      emit(["event": "native", "text": "MC session connecting: \(name)"])
    case .connected:
      emit(["event": "peerConnected", "peerId": name])
    case .notConnected:
      emit(["event": "peerDisconnected", "peerId": name,
            "reason": "session notConnected"])
    @unknown default:
      emit(["event": "native", "text": "MC unknown state for \(name)"])
    }
  }

  public func session(_ session: MCSession, didReceive data: Data,
                      fromPeer peerID: MCPeerID) {
    emit(["event": "data", "peerId": peerID.displayName,
          "data": FlutterStandardTypedData(bytes: data)])
  }

  /// Accepting the peer certificate is mandatory — without this handler the
  /// encrypted session never reaches .connected (doodlebugs lesson).
  public func session(_ session: MCSession, didReceiveCertificate
                      certificate: [Any]?, fromPeer peerID: MCPeerID,
                      certificateHandler: @escaping (Bool) -> Void) {
    certificateHandler(true)
  }

  public func session(_ session: MCSession, didReceive stream: InputStream,
                      withName streamName: String, fromPeer peerID: MCPeerID) {}

  public func session(_ session: MCSession, didStartReceivingResourceWithName
                      resourceName: String, fromPeer peerID: MCPeerID,
                      with progress: Progress) {}

  public func session(_ session: MCSession, didFinishReceivingResourceWithName
                      resourceName: String, fromPeer peerID: MCPeerID,
                      at localURL: URL?, withError error: Error?) {}
}

// MARK: - MCNearbyServiceAdvertiserDelegate

extension MultipeerBackend: MCNearbyServiceAdvertiserDelegate {
  public func advertiser(_ advertiser: MCNearbyServiceAdvertiser,
                         didReceiveInvitationFromPeer peerID: MCPeerID,
                         withContext context: Data?,
                         invitationHandler: @escaping (Bool, MCSession?) -> Void) {
    knownPeers[peerID.displayName] = peerID
    // The one decision this pipe is allowed to make, because it is the
    // framework's own hard limit and not lobby policy: a session holds at
    // most kMCSessionMaximumNumberOfPeers (8) peers *including* us. Accepting
    // a ninth would fail deeper in MC, after Dart already counted it in.
    let connected = session?.connectedPeers.count ?? 0
    if connected + 1 >= kMCSessionMaximumNumberOfPeers {
      emit(["event": "native",
            "text": "MC invitation from \(peerID.displayName) — declined, "
                  + "session at capacity (\(connected + 1)/"
                  + "\(kMCSessionMaximumNumberOfPeers))"])
      invitationHandler(false, nil)
      return
    }
    emit(["event": "native",
          "text": "MC invitation from \(peerID.displayName) — auto-accepting"])
    invitationHandler(true, session)
  }

  public func advertiser(_ advertiser: MCNearbyServiceAdvertiser,
                         didNotStartAdvertisingPeer error: Error) {
    emit(["event": "error", "operation": "advertise",
          "message": error.localizedDescription])
  }
}

// MARK: - MCNearbyServiceBrowserDelegate

extension MultipeerBackend: MCNearbyServiceBrowserDelegate {
  public func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID,
                      withDiscoveryInfo info: [String: String]?) {
    knownPeers[peerID.displayName] = peerID
    emit(["event": "peerFound", "peerId": peerID.displayName,
          "info": info ?? [:]])
  }

  public func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
    emit(["event": "peerLost", "peerId": peerID.displayName])
  }

  public func browser(_ browser: MCNearbyServiceBrowser,
                      didNotStartBrowsingForPeers error: Error) {
    emit(["event": "error", "operation": "browse",
          "message": error.localizedDescription])
  }
}
