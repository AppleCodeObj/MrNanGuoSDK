import UIKit
import WebKit
import Alamofire

/// Configure once on the main thread before creating any library screens.
public enum MrNanGuoSDK {
    public typealias LoginURLProvider = @MainActor () async throws -> URL?

    public enum LoginError: LocalizedError {
        case notConfigured
        case invalidLoginURL
        case configurationTimedOut
        case configurationChanged
        case configurationFailed(Error)
        case requestFailed(Error)
        case invalidResponse

        public var errorDescription: String? {
            switch self {
            case .notConfigured:
                return "The login service has not been configured."
            case .invalidLoginURL:
                return "The login address is invalid."
            case .configurationTimedOut:
                return "Getting the login address timed out. Please try again."
            case .configurationChanged:
                return "The login configuration changed. Please try again."
            case .configurationFailed:
                return "Could not get the login address. Please check your network and try again."
            case .requestFailed:
                return "Could not sign in. Please try again."
            case .invalidResponse:
                return "The login service returned an invalid response."
            }
        }
    }

    public struct Configuration {
        public let launchImage: UIImage?
        /// Optional endpoint. Invalid or absent endpoints fail the login request without trapping.
        public let loginURL: URL?
        public let loginURLProvider: LoginURLProvider?
        public let loginURLProviderTimeout: TimeInterval
        public let makeLoginViewController: () -> UIViewController

        public init(launchImage: UIImage?, loginURL: URL? = nil,
                    loginURLProvider: LoginURLProvider? = nil,
                    loginURLProviderTimeout: TimeInterval = 20,
                    makeLoginViewController: @escaping () -> UIViewController) {
            self.launchImage = launchImage
            self.loginURL = loginURL
            self.loginURLProvider = loginURLProvider
            self.loginURLProviderTimeout = loginURLProviderTimeout
            self.makeLoginViewController = makeLoginViewController
        }
    }

    private static var storedConfiguration: Configuration?
    private(set) static var configurationIdentifier = UUID()
    static var loginConfigurationSnapshot: (Configuration, UUID)? {
        guard let storedConfiguration else { return nil }
        return (storedConfiguration, configurationIdentifier)
    }
    static var configuration: Configuration {
        guard let configuration = storedConfiguration else {
            preconditionFailure("Call MrNanGuoSDK.configure before using MrNanGuoSDK.")
        }
        return configuration
    }

    public static func configure(_ configuration: Configuration) {
        precondition(Thread.isMainThread, "Configure MrNanGuoSDK on the main thread.")
        storedConfiguration = configuration
        let identifier = UUID()
        configurationIdentifier = identifier
        Task { @MainActor in
            guard configurationIdentifier == identifier else { return }
            MNGLoginEndpointResolver.shared.reset(for: identifier)
        }
    }

    // Persist the generated key itself so every read/write and subsequent launch uses the same key.
    static let loginStorageKey: String = {
        let registryKey = "MrNanGuoSDK.loginStorageKey.v1"
        let defaults = UserDefaults.standard
        if let key = defaults.string(forKey: registryKey), !key.isEmpty {
            return key
        }
        let key = UUID().uuidString
        defaults.set(key, forKey: registryKey)
        return key
    }()

    public static func makeRootViewController() -> UIViewController {
        _ = configuration
        return MNGEntryViewController()
    }

    public static func makeWebViewController() -> UIViewController {
        let currentConfiguration = configuration
        let path = UserDefaults.standard.string(forKey: loginStorageKey) ?? ""
        guard let url = validatedLoginPageURL(path) else {
            return currentConfiguration.makeLoginViewController()
        }
        return MNGWebContentViewController(pageURL: url)
    }

    /// Opens a page returned by a successful login, leaving the current page in place if the address is invalid.
    @MainActor
    @discardableResult
    public static func openLoginPage(_ path: String, in window: UIWindow?) -> Bool {
        guard let window, let url = validatedLoginPageURL(path) else { return false }
        window.rootViewController = MNGWebContentViewController(pageURL: url)
        return true
    }

    static func validatedLoginPageURL(_ path: String) -> URL? {
        guard let url = URL(string: path), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}

class MNGEntryViewController: UIViewController {
    lazy var launchImageView : UIImageView = {
        let image = UIImageView(frame: self.view.bounds)
        image.image = MrNanGuoSDK.configuration.launchImage
        return image
    }()
    private let reachabilityMonitor: NetworkReachabilityManager? = .default
    override func viewDidLoad() {
        super.viewDidLoad()
        reachabilityMonitor?.startListening(onUpdatePerforming: { _ in })
        launchImageView.frame = self.view.bounds
        self.view .addSubview(launchImageView)
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.view.window else { return }
            window.rootViewController = MrNanGuoSDK.makeWebViewController()
        }
    }
}
    
    class MNGWebContentViewController: UIViewController {
        private let pageURL: URL

        init(pageURL: URL) {
            self.pageURL = pageURL
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("Use init(pageURL:) to create this controller.")
        }

        private lazy var loadingIndicator: UIActivityIndicatorView = {
            let indicator = UIActivityIndicatorView(style: .large)
            indicator.hidesWhenStopped = true
            indicator.translatesAutoresizingMaskIntoConstraints = false
            return indicator
        }()
        lazy var launchImageView : UIImageView = {
            let image = UIImageView(frame: self.view.bounds)
            image.image = MrNanGuoSDK.configuration.launchImage
            return image
        }()
        lazy var contentWebView: WKWebView = {
            let userContentController = WKUserContentController()
            userContentController.add(self, name: "a")
            let config = WKWebViewConfiguration()
            config.userContentController = userContentController
            config.allowsInlineMediaPlayback = true
            config.mediaTypesRequiringUserActionForPlayback = []
            let webView = WKWebView(frame: .zero, configuration: config)
            webView.navigationDelegate = self
            webView.scrollView.delegate = self
            webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            webView.scrollView.contentInsetAdjustmentBehavior = .never
            webView.scrollView.alwaysBounceVertical = false
            webView.allowsBackForwardNavigationGestures = true
            return webView
        }()
        
        
        override func viewDidLoad() {
            super.viewDidLoad()
            self.contentWebView.frame = self.view.bounds
            self.view .addSubview(self.contentWebView)
            self.launchImageView.frame = self.view.bounds
            self.view .addSubview(self.launchImageView)
            self.view.addSubview(self.loadingIndicator)
            NSLayoutConstraint.activate([
                loadingIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                loadingIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
            loadingIndicator.startAnimating()
            contentWebView.load(URLRequest(url: pageURL))
        }
        @objc private  func dismissLoadingPlaceholder(){
               self.loadingIndicator.stopAnimating()
                self.launchImageView.isHidden = true
                self.launchImageView .removeFromSuperview()
        }
    }
    extension MNGWebContentViewController: WKNavigationDelegate,UIScrollViewDelegate, WKScriptMessageHandler  {
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            self.dismissLoadingPlaceholder()
            MNGSessionService.shared.publishPermissionState(webView: self.contentWebView)
            
        }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            MNGSessionService.shared.handleScriptMessage(webView: self.contentWebView, message: message)
        }
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            let newOffset = scrollView.contentOffset
            if newOffset.y > 0 {
                scrollView.contentOffset = .zero
            }
        }
    }

