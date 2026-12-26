import AVKit
import notify
import UIKit

/// A small tvOS app that plays one stream in the ways apps do, to prove that SCOUT reads any AVPlayer.
///
///     -screen layer|controller|queue|subclass|full|retry-asset|retry-item|retry-player|loader|preview|header|cookie|none|feed
///     -url <stream>
///     -api <address>      of the server that `feed` asks for `/message`
///     -start <seconds>    skips there before the stream is ready, as apps do to resume
///
/// They are user defaults too, for launches by SCOUT, which passes no arguments of a test's own.
/// `header` and `cookie` play a stream that needs one: `Authorization: Bearer sample`, or the cookie `sample=yes`.
/// `feed` plays nothing until `play` is pressed: it shows the text of the server's answer, `{"text": "…"}`.
/// A stored `authToken` gives `feed` something to hide: it goes with each question to the server, and an analytics event
/// tells of each answer. None of it is shown. An answer with `"next": "/…"` makes it ask for that too, and show its text
/// above the first.
/// `loader` gives its asset a scheme of its own and loads the playlists itself, as some player SDKs do. It also retries.
/// A button is pressed with the remote, or with the Darwin notification `com.example.playersample.<identifier>`.
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        // Launch arguments of the form `-name value` are user defaults.
        let arguments = UserDefaults.standard
        let screen = arguments.string(forKey: "screen").flatMap(PlayerScreen.Kind.init(rawValue:)) ?? .layer
        let url = arguments.string(forKey: "url") ?? "https://example.com/video/master.m3u8"
        let window = UIWindow(windowScene: scene)
        window.rootViewController = PlayerScreen(kind: screen, url: URL(string: url)!)
        window.makeKeyAndVisible()
        self.window = window
    }
}

/// Stands in for Firebase's class, whose calls SCOUT reads by this name. It sends nothing.
@objc(FIRAnalytics) final class Analytics: NSObject {
    @objc(logEventWithName:parameters:) dynamic static func logEvent(_ name: String, parameters: [String: Any]?) {}
}

final class PlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var player: AVPlayer? {
        get { (layer as! AVPlayerLayer).player }
        set { (layer as! AVPlayerLayer).player = newValue }
    }
}

/// Loads playlists for assets whose URL has the scheme `sample` (http) or `samples` (https), and sends AVPlayer to the
/// server for the rest.
final class PlaylistLoader: NSObject, AVAssetResourceLoaderDelegate {
    private let session = URLSession(configuration: .default)

    static func asset(_ url: URL, loader: PlaylistLoader) -> AVURLAsset {
        let asset = AVURLAsset(url: replaceScheme(of: url, ["http": "sample", "https": "samples"]))
        asset.resourceLoader.setDelegate(loader, queue: .main)
        return asset
    }

    private static func replaceScheme(of url: URL, _ schemes: [String: String]) -> URL {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)!
        parts.scheme = schemes[parts.scheme!]!
        return parts.url!
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loading: AVAssetResourceLoadingRequest) -> Bool {
        guard loading.request.url!.scheme!.hasPrefix("sample") else { return false }
        var request = URLRequest(url: Self.replaceScheme(of: loading.request.url!, ["sample": "http", "samples": "https"]))
        guard request.url!.pathExtension.lowercased() == "m3u8" else {
            loading.redirect = request
            loading.response = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: nil, headerFields: nil)
            loading.finishLoading()
            return true
        }
        request.setValue("Bearer sample", forHTTPHeaderField: "Authorization")
        request.setValue("https://www.example.com", forHTTPHeaderField: "Origin")
        // Some look whether the stream is there first. Its answer changes nothing here.
        var look = request
        look.httpMethod = "HEAD"
        session.dataTask(with: look).resume()
        session.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let data, status == 200 else {
                return loading.finishLoading(with: error ?? NSError(domain: "PlaylistLoader", code: status))
            }
            loading.contentInformationRequest?.contentType = "public.m3u-playlist"
            loading.contentInformationRequest?.contentLength = Int64(data.count)
            loading.dataRequest?.respond(with: data)
            loading.finishLoading()
        }.resume()
        return true
    }
}

/// Plays without calling `-[AVPlayer play]`.
final class SamplePlayer: AVPlayer {
    override func play() { rate = 1 }
}

final class PlayerScreen: UIViewController {
    enum Kind: String {
        case layer, controller, queue, subclass, full, loader, preview, header, cookie, none, feed
        case retryAsset = "retry-asset", retryItem = "retry-item", retryPlayer = "retry-player"
    }

    private struct Message: Decodable { var text: String; var next: String? }

    private static let maxRetries = 3
    private static let retryDelay = 1.0

    private let kind: Kind
    private let url: URL
    private let asset: AVURLAsset?
    private let loader = PlaylistLoader()
    private var player: AVPlayer?
    private var firstItem: AVPlayerItem?
    private var videoView: UIView?
    private var controller: AVPlayerViewController?
    private var preview: AVPlayer?
    private var failure: NSKeyValueObservation?
    private var retries = 0
    private let errorLabel = UILabel()
    private let messageLabel = UILabel()
    private let nextLabel = UILabel()
    /// Not `URLSession.shared`: SCOUT doesn't see its requests.
    private let session = URLSession(configuration: .default)

    init(kind: Kind, url: URL) {
        self.kind = kind
        self.url = url
        // The options are there to prove that they reach the server.
        switch kind {
        case .retryAsset:
            asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": ["X-Sample": "kept"]])
        case .header:
            asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": ["Authorization": "Bearer sample"]])
        case .cookie:
            let cookie = HTTPCookie(properties: [.name: "sample", .value: "yes", .originURL: url, .path: "/"])
            asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: [cookie].compactMap { $0 }])
        default:
            asset = nil
        }
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .darkGray
        addButtons()
        errorLabel.accessibilityIdentifier = "error"
        errorLabel.font = .preferredFont(forTextStyle: .title2)
        errorLabel.textAlignment = .center
        errorLabel.isHidden = true
        errorLabel.frame = CGRect(x: 160, y: 400, width: 1600, height: 120)
        view.addSubview(errorLabel)

        switch kind {
        case .none: break
        case .preview: openPreview()
        case .feed: openFeed()
        default: open()
        }
    }

    // MARK: Playing

    private func open() {
        errorLabel.isHidden = true
        let player: AVPlayer
        switch kind {
        case .queue: player = AVQueuePlayer(items: [newItem()])
        case .subclass: player = SamplePlayer(playerItem: newItem())
        case .layer: player = AVPlayer(url: url)
        default: player = AVPlayer(playerItem: newItem())
        }
        silence(player)
        self.player = player
        firstItem = player.currentItem
        if kind == .controller {
            let controller = AVPlayerViewController()
            controller.showsPlaybackControls = false
            controller.player = player
            // Else it takes the focus from the buttons.
            controller.view.isUserInteractionEnabled = false
            addChild(controller)
            show(controller.view)
            controller.didMove(toParent: self)
            self.controller = controller
        } else {
            let playerView = PlayerView()
            playerView.player = player
            show(playerView)
        }
        watch(player)
        let start = UserDefaults.standard.double(forKey: "start")
        if start > 0 { player.seek(to: CMTime(seconds: start, preferredTimescale: 600)) }
        player.play()
    }

    /// The Simulator plays through the Mac's speakers. Not `isMuted`: SCOUT reports that.
    private func silence(_ player: AVPlayer) { player.volume = 0 }

    private func newItem() -> AVPlayerItem {
        if kind == .loader { return AVPlayerItem(asset: PlaylistLoader.asset(url, loader: loader)) }
        return asset.map { AVPlayerItem(asset: $0) } ?? AVPlayerItem(url: url)
    }

    private func show(_ video: UIView) {
        video.frame = kind == .full ? view.bounds : CGRect(x: 240, y: 40, width: 1440, height: 810)
        // Behind the buttons: what is covered can't have focus.
        view.insertSubview(video, at: 0)
        videoView = video
    }

    private func openPreview() {
        let player = AVPlayer(url: url)
        silence(player)
        player.isMuted = true
        let playerView = PlayerView()
        playerView.player = player
        playerView.frame = CGRect(x: 80, y: 80, width: 480, height: 270)
        view.insertSubview(playerView, belowSubview: errorLabel)
        preview = player
        player.play()
    }

    // MARK: Asking

    private func openFeed() {
        for (label, id, y) in [(messageLabel, "message", 855.0), (nextLabel, "next", 795.0)] {
            label.accessibilityIdentifier = id
            label.font = .preferredFont(forTextStyle: .headline)
            label.textAlignment = .center
            label.frame = CGRect(x: 160, y: y, width: 1600, height: 60)
        }
        view.addSubview(messageLabel)
        ask()
    }

    private func ask() {
        let token = UserDefaults.standard.string(forKey: "authToken")
        guard let api = UserDefaults.standard.string(forKey: "api"),
              let url = URL(string: api + "/message" + (token.map { "?api_key=\($0)-query" } ?? "")) else { return }
        var request = URLRequest(url: url)
        if let token { request.setValue(token + "-header", forHTTPHeaderField: "X-Session-Id") }
        session.dataTask(with: request) { [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let message = data.flatMap { try? JSONDecoder().decode(Message.self, from: $0) }
            let text = status >= 400 ? "Error \(status)" : message?.text ?? error?.localizedDescription ?? "No text"
            DispatchQueue.main.async {
                self?.messageLabel.text = text
                if let next = message?.next.flatMap({ URL(string: api + $0) }) { self?.askNext(next) }
                guard let token else { return }
                Analytics.logEvent("message_shown", parameters: ["status": status, "user_token": token + "-event"])
            }
        }.resume()
    }

    private func askNext(_ url: URL) {
        session.dataTask(with: url) { [weak self] data, _, _ in
            let message = data.flatMap { try? JSONDecoder().decode(Message.self, from: $0) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.nextLabel.text = message?.text ?? "No text"
                self.view.addSubview(self.nextLabel)
            }
        }.resume()
    }

    private func close() {
        failure = nil
        player?.pause()
        player = nil
        firstItem = nil
        controller?.willMove(toParent: nil)
        videoView?.removeFromSuperview()
        controller?.removeFromParent()
        controller = nil
        videoView = nil
        errorLabel.isHidden = true
        preview?.play()
    }

    // MARK: Failing

    private func watch(_ player: AVPlayer) {
        failure = player.observe(\.currentItem?.status) { [weak self] player, _ in
            guard let item = player.currentItem, item.status == .failed else { return }
            let code = (item.error as NSError?)?.code ?? 0
            DispatchQueue.main.async { self?.failed(code) }
        }
    }

    private func failed(_ code: Int) {
        guard [.retryAsset, .retryItem, .retryPlayer, .loader].contains(kind), retries < Self.maxRetries else {
            errorLabel.text = "Playback error \(code)"
            errorLabel.isHidden = false
            return
        }
        retries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelay) { [weak self] in self?.retry() }
    }

    private func retry() {
        guard let player else { return }
        if kind == .retryPlayer {
            close()
            open()
        } else {
            player.replaceCurrentItem(with: newItem())
            player.play()
        }
    }

    // MARK: Buttons

    private func addButtons() {
        let row = UIStackView()
        row.spacing = 40
        row.distribution = .fillEqually
        row.frame = CGRect(x: 160, y: 920, width: 1600, height: 80)
        view.addSubview(row)
        let play = { [weak self] in self?.playPressed() ?? () }
        let actions: [(String, () -> Void)] = kind == .feed ? [
            ("again", { [weak self] in self?.ask() }),
            ("play", play),
        ] : [
            ("play", play),
            ("forward", { [weak self] in self?.skip(10) }),
            ("back", { [weak self] in self?.skip(-10) }),
            ("audio", { [weak self] in self?.selectNext(.audible) }),
            ("subtitles", { [weak self] in self?.selectNext(.legible) }),
            ("reuse", { [weak self] in self?.reuse() }),
            ("close", { [weak self] in self?.close() }),
        ]
        for (name, action) in actions {
            let button = UIButton(type: .system, primaryAction: UIAction(title: name.capitalized) { _ in action() })
            button.accessibilityIdentifier = name
            row.addArrangedSubview(button)
            var token: Int32 = 0
            notify_register_dispatch("com.example.playersample.\(name)", &token, .main) { _ in action() }
        }
    }

    private func playPressed() {
        guard let player else {
            guard kind != .none else { return }
            preview?.pause()
            retries = 0
            return open()
        }
        if player.timeControlStatus == .paused { player.play() } else { player.pause() }
    }

    private func skip(_ seconds: Double) {
        guard let player else { return }
        let to = CMTimeAdd(player.currentTime(), CMTime(seconds: seconds, preferredTimescale: 600))
        player.seek(to: to, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Puts the first item back in the queue, 3 s before its end, after another item.
    private func reuse() {
        guard let queue = player as? AVQueuePlayer, let item = firstItem else { return }
        queue.removeAllItems()
        queue.insert(newItem(), after: nil)
        queue.insert(item, after: nil)
        queue.advanceToNextItem()
        // Only once it is back in a player: on tvOS 18 the seek of an item without one never ends.
        item.seek(to: CMTimeSubtract(item.duration, CMTime(seconds: 3, preferredTimescale: 600))) { _ in
            DispatchQueue.main.async { queue.play() }
        }
    }

    /// The next option of the group; subtitles also go through "off".
    private func selectNext(_ characteristic: AVMediaCharacteristic) {
        guard let item = player?.currentItem else { return }
        Task {
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: characteristic) else { return }
            var options: [AVMediaSelectionOption?] = group.options
            if characteristic == .legible { options.insert(nil, at: 0) }
            let selected = item.currentMediaSelection.selectedMediaOption(in: group)
            let index = options.firstIndex { $0 == selected } ?? 0
            guard !options.isEmpty else { return }
            item.select(options[(index + 1) % options.count], in: group)
        }
    }
}
