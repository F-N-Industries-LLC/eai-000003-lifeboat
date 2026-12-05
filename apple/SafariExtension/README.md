# Lifeboat for Safari: the app extension

Safari runs a web extension only from inside an app. This folder is the native wrapper that puts the
Safari build of the Lifeboat extension (`extension/dist/safari`) into the Lifeboat app as an app
extension, and carries its pairing messages to the app.

| File | What it is |
| --- | --- |
| `Sources/LifeboatSafariExtension/SafariWebExtensionHandler.swift` | Receives what the extension sends with `browser.runtime.sendNativeMessage` and forwards it to the app's pairing socket, exactly as `shared/schema/pairing-protocol.md` says for Safari. The relaying itself is `SafariBridge` in `LifeboatHostKit`. |
| `Info.plist` | The appex's Info.plist: extension point `com.apple.Safari.web-extension`, principal class `SafariWebExtensionHandler`. Kept by hand; XcodeGen is not asked to write it. |
| `LifeboatSafariExtension.entitlements` | App Sandbox, plus the one exception that lets the handler connect to `~/Library/Application Support/Lifeboat/pairing.sock`. No network entitlement. |
| `target.yml` | The XcodeGen target. Its build copies `extension/dist/safari` (without source maps) into the appex's Resources. |
| `Package.swift`, `Tests/` | The same handler source as a Swift package, so it is compiled and tested without Xcode or Safari. |

## Build

```sh
# 1. The web extension
cd extension && npm ci && npm run build:safari        # writes extension/dist/safari

# 2. The app with the extension inside it
cd ../apple && xcodegen generate
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Lifeboat.xcodeproj -scheme Lifeboat build
```

`apple/project.yml` takes this target in with two additions (they are not made from this folder,
which only owns its own files):

```yaml
include:
  - SafariExtension/target.yml
targets:
  Lifeboat:
    dependencies:
      - target: LifeboatSafariExtension     # embeds "Lifeboat Extension.appex" in Contents/PlugIns
```

The built appex is `Lifeboat.app/Contents/PlugIns/Lifeboat Extension.appex`, bundle identifier
`app.lifeboat.Lifeboat.Extension`. Nothing generated is kept in the repository: no Xcode project, no
copy of the web extension.

## Test

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path apple/SafariExtension
```

The tests run the handler's relay against a stand-in for the app on a Unix socket: the greeting, a
poll, the app not running, the app quitting, one connection per Safari profile, and that the
entitlements and Info.plist say what the code relies on.

## Run in Safari

1. Build and open Lifeboat.app once, so Safari learns of the extension.
2. An ad hoc signed build is "unsigned" to Safari: Safari > Settings > Advanced > "Show features for
   web developers", then Develop > "Allow Unsigned Extensions" (asked again each time Safari starts).
3. Safari > Settings > Extensions > turn on Lifeboat.
4. The toolbar button opens the sidebar as a popup; "Open in a tab" inside it gives the full-height page.

## How pairing travels

```text
extension (service worker)  -- browser.runtime.sendNativeMessage -->  SafariWebExtensionHandler
        ^                                                                    |
        |   reply: {"messages":[ what the app had queued ]}                  v
        +----------------------------------------------------  SafariBridge -- pairing.sock --> Lifeboat app
```

- Every message of the protocol goes through unchanged. `{"type":"poll"}` is the extension asking for
  what is queued; it is answered and never forwarded. The extension polls once a second while one
  of its pages is open, and on a 30 second alarm otherwise.
- On connecting, the bridge introduces itself to the app with `host.hello` (`browser: "safari"`),
  as the native host does. When the app cannot be reached the reply carries `host.appNotRunning`.
- Each Safari profile runs its own copy of the extension, so each gets its own connection to the
  app; `host.hello`'s `origin` carries `?profile=<uuid>` for every profile but the default one.

## Limits, and why

- **The sandbox exception.** An app extension must be sandboxed, and a sandboxed process sees its
  own container as home, so the handler looks the real home folder up itself. Connecting to a Unix
  socket outside the container needs more than file access: the entitlement
  `com.apple.security.temporary-exception.sbpl` with one rule, `network-outbound` to exactly
  `…/Library/Application Support/Lifeboat/pairing.sock`. This was measured on macOS 27 with a small
  sandboxed, ad hoc signed program: file exceptions with or without `network.client` were refused
  ("Operation not permitted"); this rule alone connects. The Mac App Store does not accept temporary
  exceptions, so a Store build would need the socket in an app group container, which is a change
  to the shared pairing protocol and not something this folder can decide.
- **Safari Technology Preview** is not told apart from Safari: the handler has no way to learn which
  of the two started it, so it always says `safari`.
- **Never loaded into a real Safari on the build machine.** Turning an extension on in Safari's
  settings needs a person. What was verified there: the appex compiles and signs with these
  entitlements and resources (a throwaway XcodeGen project), Apple's
  `safari-web-extension-converter` accepts `extension/dist/safari` with one warning (the `incognito`
  manifest key is ignored by Safari), and the tests above.
