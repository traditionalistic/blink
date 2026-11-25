# Use Blink in an app

Blink is a Swift 6 package for declarative UI and Metal rendering. Its deployment targets are iOS 18 and
macOS 15. Native hosting, navigation, and system media presentation use UIKit. On macOS the package provides
the scene, layout, and Metal rendering APIs.

## Add the package

In Xcode, add `https://github.com/traditionalistic/blink` using the **Commit** dependency rule. Enter the full
SHA of the Blink commit you want and add the `Blink` product to the app target. A SwiftPM executable can
declare the same dependency in its manifest.

```swift
dependencies: [
  .package(url: "https://github.com/traditionalistic/blink", revision: "<full-commit-sha>")
]
```

Add `.product(name: "Blink", package: "blink")` to the target's `dependencies`. A local checkout can use
`.package(path: ...)`. SwiftPM's semver rules currently reject Blink because its Release build uses
`-cross-module-optimization` to specialize code for views defined in the app.

Xcode and Swift Build compile the package's Metal shaders into its resource bundle. The native SwiftPM build
system bundles the shader source, which Blink compiles when it initializes the Metal context.

## Host a scene on iOS

```swift
import Blink
import UIKit

struct Gallery: Blink.View {
  var body: some Blink.View {
    Blink.Text("My gallery")
  }
}

@MainActor
func makeGalleryController() -> UIViewController {
  let scene = Scene(viewport: .zero)
  Task { @UIActor in scene.setContent(Gallery()) }
  return BlinkScreenController(scene: scene)
}
```

Install the controller in your UIKit hierarchy. It updates the viewport as the window lays out and pauses
rendering when the screen is hidden. Make changes to the scene on `UIActor` and keep UIKit calls on `MainActor`.

## Crop an image

`PhotoCrop` computes a crop placement and can render an already oriented `CGImage`. Use its `aspectRatio`,
`zoom`, `angle`, and `translation` to set the framing. `PhotoCropCanvas` binds the framing to any Blink image
view that fills its assigned rectangle at the original aspect ratio. It supports pan, pinch, and rotation.

`BlinkPickedPhoto.importing(_:)` normalizes the image orientation and limits the longest edge to 2048 pixels.
It owns the resulting temporary file. `photo.cropped(crop)` makes a separate photo. Keep the returned value
alive while using its URL, or copy the file to storage owned by your app. On iOS, `BlinkPhotoPicker` supplies
the same type from the system picker.

See [PhotoCrop](../Sources/Blink/View/PhotoCrop.swift) and [BlinkPickedPhoto](../Sources/Blink/View/PickedPhoto.swift).
