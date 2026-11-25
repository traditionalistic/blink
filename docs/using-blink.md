# Use Blink in an app

Blink is a Swift 6 package for declarative UI and Metal rendering. Its deployment targets are iOS 18 and
macOS 15. Native hosting, navigation, and system media presentation use UIKit. On macOS the package provides
the scene, layout, and Metal rendering APIs.

## Add the package

In Xcode, add `https://github.com/traditionalistic/blink`, choose a version such as `0.7.1`, and add the
`Blink` product to the app target. SwiftPM can declare the same dependency in a manifest.

```swift
dependencies: [
  .package(url: "https://github.com/traditionalistic/blink", exact: "0.7.1")
]
```

Add `.product(name: "Blink", package: "blink")` to the target's `dependencies`. Use `.package(path: ...)`
for a local checkout or `.package(url: ..., revision: ...)` for a specific commit.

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

When the host encounters a UIKit view inside a Blink scroll container, it presents Metal frames in UIKit’s
Core Animation transactions on the main thread for the rest of that attachment. This reduces the visible
lag between native controls and the surrounding Blink content during scrolling.

## Observe window activity

Read `@Environment(\.scenePhase)` to pause work while the host window is inactive or in the background.

```swift
struct RefreshStatus: Blink.View {
  @Blink.Environment(\.scenePhase) private var phase
  let setRefreshing: @Blink.UIActor (Bool) -> Void

  var body: some Blink.View {
    Blink.Text(phase == .active ? "Refresh enabled" : "Refresh paused")
      .onChange(of: phase, initial: true) { _, phase in setRefreshing(phase == .active) }
  }
}
```

`BlinkHostView` follows the window's `UIWindowScene` and pauses rendering when that scene enters the background.
Windows without a `UIWindowScene` follow the UIKit application lifecycle. A scene starts inactive before its host
joins a window. A custom host, including a macOS host, can supply the phase using `Scene.updateEnvironment`.

## Register hardware keyboard shortcuts on iOS

Attach a shortcut to a button to invoke the same action as a tap. Command is the default modifier. An ordinary
text label provides the command's discoverability title.

```swift
Blink.Button("Refresh", action: refresh)
  .keyboardShortcut(Blink.KeyboardShortcut(.character("r")))
  .disabled(isRefreshing)
```

Use `.keyboardShortcut(_:title:action:)` on any view to attach an independent action. Commands are available
while the declaration is mounted and enabled and its screen is active. When several enabled declarations
register the same combination in one scene, the first live registration takes precedence. UIKit gives text
editing and focus their normal priority.

`BlinkScreenController` installs commands automatically. A standalone `BlinkHostView` participates in the
responder chain when it or a UIKit descendant is first responder.

## Open a URL

`Link` opens its destination with the system URL handler by default. Override `openURL` to route links within
a view hierarchy. Return `.handled` after handling the URL, `.discarded` to decline it, `.systemAction` to let
the system open it, or `.systemAction(replacement)` to send a different URL to the system.

```swift
Blink.Link("Help", destination: helpURL)
  .environment(\.openURL, Blink.OpenURLAction { url in
    if showHelpInApp(url) { return .handled }
    return .systemAction
  })
```

Read `@Blink.Environment(\.openURL)` to open a URL from an action. The optional completion runs on `UIActor`
and reports whether the app handled the URL or whether the platform accepted the open request.

Set `\.openURL` on a subtree to activate its inline `Text` links. Use `Blink.OpenURLAction()` for the default
system handler. `.onLinkTap` still routes inline links as strings. Within `Text`, the closest explicit route
takes precedence. `Link` and programmatic calls use the typed `openURL` action.

## Apply adaptive colors

`Color` resolves a solid sRGB color for the current appearance and contrast. Use system roles like `.primary`
and `.systemBackground`, provide a pair with `Color(light:dark:)`, or load a bundle asset with
`Color(named:bundle:)`. A custom palette can supply increased-contrast values with
`Color(light:dark:highContrastLight:highContrastDark:)`. Name lookup returns `nil` for a missing asset.

```swift
VStack {
  Text("Audio")
  Slider(value: .constant(0.5))
}
.foregroundStyle(.primary)
.tint(Color(named: "BrandAccent", bundle: .main) ?? .systemBlue)
.background(.systemBackground)
```

Foreground color resolves in each descendant's `colorScheme` and `colorSchemeContrast`. A fixed `.foregroundColor`
overrides it in a nested scope. Blink toggles, sliders, and progress indicators use inherited `.tint`.
`BlinkHostView` updates contrast when UIKit reports a change. A macOS host can set `colorSchemeContrast` through
`Scene.updateEnvironment` using `NSWorkspace.accessibilityDisplayShouldIncreaseContrast`. Views can read the value
with `@Environment(\.colorSchemeContrast)`. Qualify `Blink.Color` in a file that also imports SwiftUI.

UIKit loads standard and increased-contrast variants for system and asset colors. On macOS, these colors capture
the AppKit contrast active at construction. An explicit four-color palette adapts on either platform.

## Resolve a custom shape style

Implement `ShapeStyle` to derive paint from the current environment. The resolved type determines where the
style can be used. Solid colors and linear gradients can fill or stroke. Radial gradients fill, and angular
gradients stroke.

```swift
struct SurfaceGradient: ShapeStyle {
  func resolve(in environment: EnvironmentValues) -> LinearGradient {
    LinearGradient(colors: [
      Color.systemBackground.resolve(in: environment),
      Color.secondarySystemBackground.resolve(in: environment),
    ], axis: .vertical)
  }
}

Rectangle()
  .fill(SurfaceGradient())
  .strokeBorder(Color.primary, lineWidth: 1)
```

The same fill style works in `.background(SurfaceGradient(), cornerRadius: 8)`. Use `.foregroundStyle(Color)`
for text and template images.
When both a fill and an outline use gradients, the renderer uses the outline's gradient and the fill's first color.

## Crop an image

`PhotoCrop` computes a crop placement and can render an already oriented `CGImage`. Use its `aspectRatio`,
`zoom`, `angle`, and `translation` to set the framing. `PhotoCropCanvas` binds the framing to any Blink image
view that fills its assigned rectangle at the original aspect ratio. It supports pan, pinch, and rotation.

`BlinkPickedPhoto.importing(_:)` normalizes the image orientation and limits the longest edge to 2048 pixels.
It owns the resulting temporary file. `photo.cropped(crop)` makes a separate photo. Keep the returned value
alive while using its URL, or copy the file to storage owned by your app. On iOS, `BlinkPhotoPicker` supplies
the same type from the system picker.

See [PhotoCrop](../Sources/Blink/View/PhotoCrop.swift) and [BlinkPickedPhoto](../Sources/Blink/View/PickedPhoto.swift).
