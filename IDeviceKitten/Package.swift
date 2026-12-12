// swift-tools-version: 5.9
//
// IDeviceKit (MIT, khcrysalis), vendored into Assign and extended for on-device installs.
// The IDevice binary is jkcoxson/idevice (MIT) built from source for aarch64-apple-ios by
// scripts/build-idevice.sh (run in CI before xcodebuild). It is not committed.
import PackageDescription

let package = Package(
	name: "IDeviceKit",
	platforms: [
		.iOS(.v15),
		.macOS(.v12),
	],
	products: [
		.library(name: "IDevice", targets: ["IDevice"]),
		.library(name: "IDeviceSwift", targets: ["IDeviceSwift"]),
	],
	targets: [
		.binaryTarget(
			name: "IDevice",
			path: "IDevice.xcframework"
		),
		.target(
			name: "IDeviceSwift",
			dependencies: ["IDevice"]
		),
	]
)
