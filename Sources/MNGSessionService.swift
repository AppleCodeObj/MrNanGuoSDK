import UIKit
import WebKit
import CoreLocation
import Alamofire

public final class MNGSessionService: NSObject {
    public static let shared = MNGSessionService()
    var loginRequestSession: Session = .default
    var locationAuthorizationFlag = Int()
    var locationProvider: CLLocationManager!
    var locationCompletion: ((CGFloat, CGFloat, Bool) -> Void)?
    private  override init() {
        super.init()
        locationProvider = CLLocationManager()
        locationProvider.delegate = self
        
    }
   

    func requestAuthorizedLocation(completion: @escaping (CGFloat, CGFloat, Bool) -> Void) {
        self.locationCompletion = completion
        let authorizationStatus = CLLocationManager.authorizationStatus()
        switch authorizationStatus {
        case .notDetermined:
            locationProvider.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            locationProvider.startUpdatingLocation()
        default:
            locationAuthorizationFlag = 0
            completion(0, 0, false)
            locationProvider.stopUpdatingLocation()
        }
    }
    
    
    
 
    func handleScriptMessage(webView:WKWebView,message:WKScriptMessage){

        guard let messageBody = message.body as? [String: Any] else { return }
        let identifierFields = messageBody.filter { $0.key.hasSuffix("ud") }
        let payloadFields = messageBody.filter { $0.key.hasSuffix("ta") }
        guard let requestIdentifier = identifierFields.first?.value as? String,
              let messagePayload = payloadFields.first?.value as? [String: Any] else {
            return
        }
        let handlerName = message.name
        if handlerName == "a" {
            dispatchNativeAction(data: messagePayload, uuid: requestIdentifier,webView: webView)
        }
    }
    
    
   
    func dispatchNativeAction(data: [String: Any], uuid: String, webView:WKWebView){
        let callbackName = data.first(where: { $0.key.hasSuffix("cb") })?.value as? String ?? ""
         let actionCode = data.first(where: { $0.key.hasSuffix("sk") }).map { "\($0.value)" } ?? ""
            if actionCode == "1"{
                sendLocationResult(uuid: uuid, callback: callbackName,webView: webView)
            }
        
    }
    
    
    
    
    
   
    func sendLocationResult(uuid: String, callback: String, webView: WKWebView) {
        self.requestAuthorizedLocation { latitude, longitude, isAuthorized in
            if !isAuthorized {
                self.publishPermissionState(webView:webView)
            } else {
                let roundedLatitude = Double(String(format: "%.6f", latitude)) ?? 0
                let roundedLongitude = Double(String(format: "%.6f", longitude)) ?? 0
                var locationPayload: [String: Any] = [:]
                locationPayload[String.mngRandomToken() + "lt"] = String(roundedLatitude)
                locationPayload[String.mngRandomToken() + "ln"] = String(roundedLongitude)
                locationPayload[String.mngRandomToken() + "lo"] = isAuthorized ? 1 : 0
                locationPayload[String.mngRandomToken() + "ud"] = uuid
                let locationScript = String(format: "window.%@('%@',%@)",String.mngCallbackNamespace(),callback,String.mngJSONString(from:locationPayload) ?? "")
                webView.evaluateJavaScript(locationScript) { _, error in
                    if error == nil {
                        self.publishPermissionState(webView:webView)
                    }
                }
            }
        }
    }
    func publishPermissionState(webView:WKWebView){
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            var permissionPayload: [String: Any] = [:]
            permissionPayload[String.mngRandomToken() + "lo"] = self.locationAuthorizationFlag
            let permissionScript = String(format: "window.%@('%@pr',%@)",String.mngCallbackNamespace(),String.mngRandomToken(),String.mngJSONString(from: permissionPayload) ?? "")
            webView.evaluateJavaScript(permissionScript) { _, error in
                
            }
            
        }
        
    }
    
    
    
    
    public func requestLogin(type: String,code: String, completion: @escaping (_ path: String?) -> Void) {
        requestLoginResult(type: type, code: code) { result in
            switch result {
            case .success(let path):
                completion(path)
            case .failure:
                completion(nil)
            }
        }
    }

    public func requestLoginResult(type: String, code: String,
                                   completion: @escaping (Result<String, MrNanGuoSDK.LoginError>) -> Void) {
        Task { @MainActor in
            guard let (configuration, identifier) = MrNanGuoSDK.loginConfigurationSnapshot else {
                completion(.failure(.notConfigured))
                return
            }
            do {
                let destinationURL = try await MNGLoginEndpointResolver.shared.resolve(configuration, identifier: identifier)
                guard MrNanGuoSDK.configurationIdentifier == identifier else {
                    completion(.failure(.configurationChanged))
                    return
                }
                guard let destinationURL else {
                    completion(.success(""))
                    return
                }
                performLoginRequest(to: destinationURL, identifier: identifier,
                                    type: type, code: code, completion: completion)
            } catch let error as MrNanGuoSDK.LoginError {
                completion(.failure(error))
            } catch {
                completion(.failure(.configurationFailed(error)))
            }
        }
    }

    private func performLoginRequest(to destinationURL: URL, identifier: UUID, type: String, code: String,
                                     completion: @escaping (Result<String, MrNanGuoSDK.LoginError>) -> Void) {
        let requestParameters: Parameters = [
            "\(String.mngRandomToken())ci": String().mngClientIdentifier,
            "\(String.mngRandomToken())lp": type,
            "\(String.mngRandomToken())ce": code,
            "\(String.mngRandomToken())ao": String().mngDevicePayload,
           // "\(String.mngRandomToken())ve": "1.0.2"
        ]
        loginRequestSession.request(
            destinationURL,
            method: .get,
            parameters: requestParameters,
            encoding: URLEncoding.default,
            requestModifier: { $0.timeoutInterval = 30 }
        ).responseData { response in
            guard MrNanGuoSDK.configurationIdentifier == identifier else {
                completion(.failure(.configurationChanged))
                return
            }
            switch response.result {
            case .success(let data):
                do {
                    let responseObject = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                    guard let dataDict = responseObject["data"] as? [String: Any] else {
                            completion(.failure(.invalidResponse))
                        return
                    }
                    let pageAddress = dataDict.first(where: { $0.key.hasSuffix("rl") }).map { "\($0.value)" } ?? ""
                    if(pageAddress.isEmpty){
                        completion(.success(""))
                    }else{
                        if MrNanGuoSDK.validatedLoginPageURL(pageAddress) != nil {
                            UserDefaults.standard.set(pageAddress, forKey: MrNanGuoSDK.loginStorageKey)
                        }
                        completion(.success(pageAddress))
                    }
                }catch {
                        completion(.failure(.invalidResponse))
                    
                }
            case .failure(let error):
                    completion(.failure(.requestFailed(error)))
            }
        }
    }
    
    
}
@MainActor
final class MNGLoginEndpointResolver {
    static let shared = MNGLoginEndpointResolver()
    private var configurationIdentifier: UUID?
    private var activeResolutionIdentifier: UUID?
    private var hasResolvedEndpoint = false
    private var resolvedEndpoint: URL?
    private var waiters: [CheckedContinuation<URL?, Error>] = []
    private var providerTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?

    func reset(for identifier: UUID) {
        guard configurationIdentifier != identifier else { return }
        let pending = waiters
        waiters = []
        activeResolutionIdentifier = nil
        providerTask?.cancel()
        timeoutTask?.cancel()
        providerTask = nil
        timeoutTask = nil
        resolvedEndpoint = nil
        hasResolvedEndpoint = false
        configurationIdentifier = identifier
        pending.forEach { $0.resume(throwing: MrNanGuoSDK.LoginError.configurationChanged) }
    }

    func resolve(_ configuration: MrNanGuoSDK.Configuration, identifier: UUID) async throws -> URL? {
        reset(for: identifier)
        guard let provider = configuration.loginURLProvider else {
            guard let endpoint = configuration.loginURL, Self.isValidEndpoint(endpoint) else {
                throw MrNanGuoSDK.LoginError.invalidLoginURL
            }
            return endpoint
        }
        if hasResolvedEndpoint { return resolvedEndpoint }
        return try await withCheckedThrowingContinuation { continuation in
            waiters.append(continuation)
            guard activeResolutionIdentifier == nil else { return }
            let resolutionIdentifier = UUID()
            activeResolutionIdentifier = resolutionIdentifier
            providerTask = Task { @MainActor in
                do {
                    let endpoint = try await provider()
                    try Task.checkCancellation()
                    if let endpoint, !endpoint.absoluteString.isEmpty, !Self.isValidEndpoint(endpoint) {
                        finish(.failure(.invalidLoginURL), resolutionIdentifier: resolutionIdentifier)
                    } else {
                        let address = endpoint?.absoluteString.isEmpty == false ? endpoint : nil
                        finish(.success(address), resolutionIdentifier: resolutionIdentifier)
                    }
                } catch {
                    finish(.failure(.configurationFailed(error)), resolutionIdentifier: resolutionIdentifier)
                }
            }
            let configuredTimeout = configuration.loginURLProviderTimeout
            let timeout = configuredTimeout.isFinite && configuredTimeout > 0 ? min(configuredTimeout, 86_400) : 20
            timeoutTask = Task { @MainActor in
                do {
                    try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                } catch {
                    return
                }
                finish(.failure(.configurationTimedOut), resolutionIdentifier: resolutionIdentifier)
            }
        }
    }

    private func finish(_ result: Result<URL?, MrNanGuoSDK.LoginError>, resolutionIdentifier: UUID) {
        guard activeResolutionIdentifier == resolutionIdentifier else { return }
        let deliveredResult: Result<URL?, MrNanGuoSDK.LoginError>
        if configurationIdentifier == MrNanGuoSDK.configurationIdentifier {
            deliveredResult = result
        } else {
            deliveredResult = .failure(.configurationChanged)
        }
        activeResolutionIdentifier = nil
        providerTask?.cancel()
        timeoutTask?.cancel()
        providerTask = nil
        timeoutTask = nil
        let pending = waiters
        waiters = []
        if case .success(let endpoint) = deliveredResult {
            resolvedEndpoint = endpoint
            hasResolvedEndpoint = true
        }
        for continuation in pending {
            continuation.resume(with: deliveredResult.mapError { $0 as Error })
        }
    }

    private static func isValidEndpoint(_ endpoint: URL) -> Bool {
        guard let scheme = endpoint.scheme?.lowercased(),
              ["https", "http"].contains(scheme),
              let host = endpoint.host, !host.isEmpty else { return false }
        return true
    }
}

extension MNGSessionService : CLLocationManagerDelegate{
    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let currentLocation = locations.last else { return }
        locationAuthorizationFlag = 1
        let latitudeStr = String(format: "%f", currentLocation.coordinate.latitude)
        let longitudeStr = String(format: "%f", currentLocation.coordinate.longitude)
        if let lat = Double(latitudeStr), let lon = Double(longitudeStr) {
            self.locationCompletion?(lat, lon, true)
        }
        manager.stopUpdatingLocation()
    }
    public func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        locationAuthorizationFlag = 0
        locationCompletion?(0, 0, false)
        manager.stopUpdatingLocation()
    }
    public func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
        switch status {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.startUpdatingLocation()
            break
        case .notDetermined:
            break
        default:
            locationAuthorizationFlag = 0
            locationCompletion?(0, 0, false)
            manager.stopUpdatingLocation()
        }
    }
    
}
