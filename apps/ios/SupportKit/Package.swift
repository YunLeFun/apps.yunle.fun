// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "YunleFeedback",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "YunleFeedback", targets: ["YunleFeedback"])],
    targets: [.target(name: "YunleFeedback"), .testTarget(name: "YunleFeedbackTests", dependencies: ["YunleFeedback"])]
)
