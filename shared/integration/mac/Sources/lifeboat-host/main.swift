import Foundation
import LifeboatHostKit

// Byte for byte the same program as apple/App/NativeHost/main.swift, for runs where Lifeboat.app
// has not been built: run.sh prefers the copy inside apple/build's Lifeboat.app when it exists.
exit(NativeHost.main())
