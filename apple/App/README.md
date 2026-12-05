# The Lifeboat app target

The bundle around the packages. There is no logic here.

- `Sources/main.swift`: one line, `LifeboatApplication.main()`. The app itself is in
  `../Packages/LifeboatUI/Sources/LifeboatUI/Shell`.
- `NativeHost/main.swift`: the `lifeboat-host` executable a browser starts for the extension. It
  is `exit(NativeHost.main())`; the host is the LifeboatHostKit library of LifeboatCore. It is
  copied into the app beside the app's own executable.
- `Resources/`: for images and other resources of the app target. The icon comes from
  `../../shared/brand/Lifeboat.icns`.
- `Tests/`: tests of the built `Lifeboat.app` (its Info.plist, what is embedded in it, how its
  executable treats its arguments). They read the app beside the test bundle and are run by
  `scripts/test.sh` with `xcrun xctest`.
- `Info.plist` and `Lifeboat.entitlements` are written by XcodeGen from `../project.yml`. Change
  them there.

Build, test and run:

```sh
apple/scripts/build.sh
apple/scripts/test.sh
apple/build/Build/Products/Debug/Lifeboat.app/Contents/MacOS/Lifeboat --demo
```

See `../Packages/LifeboatUI/README.md` for the rest.
