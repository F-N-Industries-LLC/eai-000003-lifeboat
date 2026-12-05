import Foundation
import LifeboatHostKit

// The native-messaging host: the small program a browser starts for the Lifeboat extension. It
// relays between the extension and the app and holds no logic of its own (LifeboatHostKit does).
exit(NativeHost.main())
