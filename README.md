# MrNanGuoSDK

iOS 16+ / Swift 5 的独立 CocoaPods 静态 Framework 项目。只有三个业务源码文件，不包含 App、示例登录页面或图片资源：

```text
MrNanGuoSDK/
├── Sources/
│   ├── MNGEntryViewController.swift
│   ├── MNGSessionService.swift
│   └── MNGPlatformExtensions.swift
├── MrNanGuoSDK.podspec
├── MrNanGuoSDK.xcodeproj
├── MrNanGuoSDK.xcworkspace
├── Podfile
└── Podfile.lock
```

## 开发和编译库

已安装 Alamofire 依赖。打开 `MrNanGuoSDK.xcworkspace`，选择 `MrNanGuoSDK` scheme 和 iOS 设备或模拟器，执行 Product → Build（⌘B）。这是库项目，没有可运行的 App target。

重新安装依赖：

```sh
cd ~/Desktop/MrNanGuoSDK
pod install
```

命令行编译：

```sh
xcodebuild -workspace MrNanGuoSDK.xcworkspace \
  -scheme MrNanGuoSDK -configuration Release \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

Xcode target 设置 `MACH_O_TYPE = staticlib`，podspec 设置 `static_framework = true`。
`pod install` 提示没有 host target 是纯库项目的正常提示。

## 在其他 App 中使用

在宿主 App 的 Podfile 中添加以下内容（target 名称换成实际 App 名称）：

```ruby
platform :ios, '16.0'

target 'YourApp' do
  use_frameworks! :linkage => :static
  pod 'MrNanGuoSDK', :path => '/Users/mac/Desktop/MrNanGuoSDK'
end
```

执行 `pod install` 并打开宿主的 `.xcworkspace`。
CocoaPods 会自动编译这三个源码文件并安装 Alamofire 依赖。无需再手动拖入本项目构建的 Framework。

## 外部配置

在宿主 App 的主线程上、创建库页面或发起登录请求之前配置：

```swift
import UIKit
import MrNanGuoSDK

MrNanGuoSDK.configure(.init(
    launchImage: UIImage(named: "YourLaunchImage"),
    loginURL: URL(string: "https://your-server.example/login"),
    makeLoginViewController: { YourLoginViewController() }
))
window?.rootViewController = MrNanGuoSDK.makeRootViewController()
```

- `launchImage`：宿主加载后传入的图片，允许为 `nil`，用于库中的所有启动占位图。
- `loginURL`：可选的登录接口，无内置业务地址。允许传入 `nil`、空 URL 或相对 URL；配置和根页面创建不会因此崩溃。发起请求时才校验 HTTP(S) 协议及非空主机名，不合法则不发网络请求，异步在主线程回调 `nil`，由宿主处理失败。IP 地址形式的 HTTP(S) 接口也可使用。
- 不要对外部字符串使用 `URL(string: value)!`；传入 `URL(string: value)` 即可，让解析失败得到的 `nil` 交给 SDK 处理。
- `makeLoginViewController`：当没有缓存登录地址时，调用此闭包创建宿主登录页面；可以返回导航控制器。

`YourLoginViewController` 由宿主 App 自行实现，不属于库。本库不含 `@main`、AppDelegate、Storyboard、entitlements 或宿主图片。
SceneDelegate 项目请使用对应 scene 的 window。

## 异步获取登录地址（1.1.0 起）

当登录地址来自 CloudKit 等异步来源时，在主线程配置 `loginURLProvider`。提供器在首次登录请求时才执行，启动和创建根页面不会执行它：

```swift
import CloudKit
import UIKit
import MrNanGuoSDK

MrNanGuoSDK.configure(.init(
    launchImage: UIImage(named: "YourLaunchImage"),
    loginURLProvider: {
        let database = CKContainer(identifier: "iCloud.com.yourteam.appconfig").publicCloudDatabase
        let record = try await database.record(for: CKRecord.ID(recordName: "LoginConfiguration"))
        let text = (record["loginURL"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard let endpoint = URL(string: text) else { throw URLError(.badURL) }
        return endpoint
    },
    loginURLProviderTimeout: 20,
    makeLoginViewController: { YourLoginViewController() }
))
```

将 Container、记录名、字段名和页面替换为宿主自己的值。CloudKit capability、权限和生产环境配置仍由宿主负责，SDK 不绑定 CloudKit 或某个 Container。

- 一键登录、账号密码登录和苹果登录共用同一获取流程；获得有效地址后才发送登录请求。
- 多个并发登录共用一次地址获取，但地址准备好后，各自的登录请求仍独立执行。宿主仍应禁用正在提交的按钮，防止重复登录。
- 成功返回的地址缓存在内存中，后续登录直接复用；成功返回 `nil` 或空 URL 也会缓存，表示明确不使用网页登录。
- 提供器抛错或超时不会缓存失败，下次登录重新获取。网络失败应 `throw`，不要用 `try?` 将失败转成 `nil`，也不要用 `URL(string: text)!` 强制解包。
- 提供器默认超时 20 秒。正的有限超时最多为一天；非正数或非有限值使用默认值。超时不依赖提供器主动响应取消，晚到的旧结果会被忽略。
- 同时传入 `loginURL` 和提供器时，以提供器为准；获取失败不会偷偷回退到固定地址。
- 再次 `configure` 会清除地址缓存，并让旧配置下仍在等待或请求中的调用返回 `configurationChanged`。缓存不跨 App 启动持久化。

建议使用明确区分成功和失败的新接口：

```swift
MNGSessionService.shared.requestLoginResult(
    type: "\(String.mngRandomToken())cl",
    code: String().mngClientIdentifier
) { result in
    switch result {
    case .success(let path):
        if path.isEmpty {
            // 配置明确为空，或登录接口未返回网页地址：继续宿主的登录流程。
        } else {
            // 地址有效时进入网页。
            MrNanGuoSDK.openLoginPage(path, in: self.view.window)
        }
    case .failure(let error):
        // 结束页面等待状态并提示重试；不要把失败当成本地登录指令。
        // error 可区分 configurationFailed、configurationTimedOut、invalidLoginURL 等情况。
        print(error.localizedDescription)
    }
}
```

所有登录回调都在主线程异步执行。原来的 `requestLogin(type:code:completion:)` 也会等待提供器：成功时回调地址或空字符串，失败时回调 `nil`。不传提供器的固定 `loginURL` 接入保持兼容。

此接口从 `1.1.0` 起提供；`1.0.1` 及更早版本不包含它。

## 宿主登录对接

保留原有登录请求方法和服务端协议。以一键登录为例：

```swift
MNGSessionService.shared.requestLogin(
    type: "\(String.mngRandomToken())cl",
    code: String().mngClientIdentifier
) { path in
    guard let path = path else {
        // 请求或解析失败，由宿主提示。
        return
    }
    guard !path.isEmpty else {
        // 没有返回网页地址，由宿主继续自己的登录流程。
        return
    }
    MrNanGuoSDK.openLoginPage(path, in: self.view.window)
}
```

苹果登录传入 `type: "\(String.mngRandomToken())ap"` 和 Apple authorization code。
账号密码登录传入 `type: "\(String.mngRandomToken())pw"` 和 `Data("\(account),\(password)".utf8).base64EncodedString()`。
登录按钮、输入框、Apple 授权流程、错误提示及宿主自己的登录逻辑均由宿主实现。

## 随机缓存 key

从 `1.2.0` 起，`makeRootViewController()` 校验并恢复已保存的 HTTPS 网页地址。缓存为空或格式无效时，SDK 使用 `makeLoginViewController` 显示登录页。收到非空登录结果后，宿主可调用 `openLoginPage(_:in:)`，地址无效时会留在当前页面。

首次使用生成 UUID，UUID 本身保存在当前 App 的 UserDefaults 中。启动判断、登录成功写入、WebView 加载读取都共用这个随机 key，App 重启后也保持一致。每个宿主 App 的记录独立。清除 App 数据后会重新生成。
原项目的 `login_success` 和旧 `ReactWeb` 命名空间的缓存不迁移，首次接入需重新登录。

## 宿主权限

定位功能需要宿主在 Info.plist 设置 `NSLocationWhenInUseUsageDescription`。
宿主如实现 Apple 登录，需要启用 Sign in with Apple capability。相机、麦克风等权限按宿主实际网页功能配置。

## CocoaPods 发布与版本

源码仓库：https://github.com/AppleCodeObj/MrNanGuoSDK

公共 Specs 中发布成功后，宿主可使用：

```ruby
pod 'MrNanGuoSDK', '~> 1.2'
```

也可以直接从 Git tag 接入：

```ruby
pod 'MrNanGuoSDK', :git => 'https://github.com/AppleCodeObj/MrNanGuoSDK.git', :tag => '1.2.0'
```

维护者发布新版本时，先更新 podspec 版本号、提交源码并推送同名 tag，再执行：

```sh
pod spec lint MrNanGuoSDK.podspec --allow-warnings
pod trunk push MrNanGuoSDK.podspec --allow-warnings
```

静态 Framework 的代码会链接进宿主 App。手动分发 Framework 时还需处理 Alamofire、设备/模拟器架构及 Swift 编译器兼容性；建议使用上述 CocoaPods 源码接入方式。

## 命名约定

库自有类型采用 `MNG` 前缀；String、UIWindow 扩展采用 `mng` 前缀，降低与宿主扩展的命名冲突。主入口保持 `MrNanGuoSDK`。登录接口为 `MNGSessionService.shared.requestLogin(type:code:completion:)`。

## 回归测试

`MrNanGuoSDKTests` 验证空配置、空 URL、相对地址、缺少主机名及非 HTTP(S) 协议不会导致启动崩溃，失败回调在主线程异步返回且保留已有登录缓存。测试代码不随 Pod 源码分发。

## 1.0.1 更新

`loginURL` 支持 `nil`。空地址、相对地址、缺少主机名及非 HTTP(S) 地址不再导致配置阶段崩溃。发起登录时才校验；无效地址不发网络请求，在主线程异步回调 `nil`。外部字符串请使用 `URL(string: value)`，不使用强制解包 `!`。

## 1.1.0 更新

新增异步 `loginURLProvider`、并发共享地址获取、成功结果缓存、默认 20 秒的获取超时与明确错误类型的 `requestLoginResult` 接口。原 `requestLogin` 保留 `nil`（失败）、空字符串（继续宿主流程）及地址字符串的返回约定。共 8 项回归测试覆盖异步获取与旧接口兼容行为。
