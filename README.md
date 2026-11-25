# Blink

Blink is a Swift 6 SDK for building declarative interfaces rendered with Metal. On iOS, you can embed a Blink scene in a UIKit app with `BlinkScreenController`. On macOS, the SDK provides scene, layout, and rendering APIs for custom hosts.

Blink supports iOS 18 and macOS 15 or later.

## Installation

You need access to the Blink GitHub repository. In Xcode, choose **File → Add Package Dependencies**, enter `https://github.com/traditionalistic/blink`, select version `0.7.1`, and add the `Blink` product to your app target.

With SwiftPM, add this dependency to `Package.swift`.

```swift
.package(url: "https://github.com/traditionalistic/blink", exact: "0.7.1")
```

Add `.product(name: "Blink", package: "blink")` to your target's dependencies.

The integration guide includes an example iOS screen and covers window lifecycle, keyboard shortcuts, and URL routing. [Integration guide](docs/using-blink.md)

## Run the demo

With XcodeGen installed, generate the demo project and open it in Xcode.

```sh
cd Demo
xcodegen generate
open BlinkDemo.xcodeproj
```
