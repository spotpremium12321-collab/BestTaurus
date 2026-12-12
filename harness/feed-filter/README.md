# Now Playing feed regression harness

Run `sh harness/feed-filter/build.sh` with Xcode and a booted iOS simulator.
Synthetic protobufs check that repeated ad entries above or below lyrics are removed,
other entries remain intact, and clean, malformed and singleton payloads pass through.
These fixtures do not replace testing a real Spotify response on device.
