# TV Remote for Mac

Control an Android TV or Google TV from a compact Mac window. The Mac and TV need to be on the same local network. The TV needs Android TV Remote Service v2.

1. Open **TV Remote.app** and allow Local Network access if macOS asks.
2. Turn on the TV and select it under **Nearby TVs**. If it doesn't appear, use the IP address shown in the TV's network settings.
3. Enter the six-character code on the TV. TV Remote remembers one paired TV for reconnecting.

With the remote window focused, use the arrow keys to navigate, Return to select, Esc to go back and Space to play or pause. The window also has Home, Settings, power, volume and playback controls. Some TVs stop accepting network commands in standby. Volume and media command behavior can depend on the TV, audio device or app.

## Build

Requires macOS 14 or later and the Swift compiler from Xcode or the Xcode command line tools. The app uses SwiftUI, Network and Security and has no external runtime dependencies.

```sh
./build-app.sh
```

Open `dist/TV Remote.app`. Pass an output directory followed by `--universal` to build for Apple silicon and Intel. The build is ad hoc signed for local use.

The app generates its local pairing identity on first use and stores it in `~/Library/Application Support/TV Remote` with owner-only permissions. The saved TV record contains the address and the certificate fingerprint used to verify reconnects. Pairing requests and remote commands travel directly to the selected TV.

Protocol reference: [androidtvremote2](https://github.com/tronikos/androidtvremote2).
