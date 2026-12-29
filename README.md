# Netfix

A personal film library and player for the Mac, for home use. It finds the films on a shared disk on
your network, groups them like a streaming app (Continue Watching, Recently Added, Watched), fetches
posters and scores, and plays them with mpv.

## Install

On an Apple silicon Mac, paste this in Terminal:

```bash
curl -L https://github.com/gsirbu/Netfix/releases/latest/download/Netfix.zip -o /tmp/Netfix.zip && ditto -x -k /tmp/Netfix.zip /Applications && open /Applications/Netfix.app
```

Installing this way avoids the "Apple could not verify" warning that a zip downloaded in a browser
gets, because the app is not notarized.

## Updates

Netfix checks this repository's releases a few times a day and shows an **Update to …** button in
its top bar when there is a newer one. One click downloads it, swaps the app and restarts.
*Netfix → Check for Updates…* looks right away.

## Sync between Macs

Settings, API keys and watch progress are kept in iCloud Drive, in a folder called `Netfix`, so
every Mac signed in to the same iCloud account stays in step. Watch progress is also written to a
hidden `.netfix` folder on the network disk.

## Build and release

Needs Xcode. The version number lives in the `VERSION` file.

```bash
./build.sh            # build into build/Netfix.app
./build.sh install    # build and copy to /Applications
./build.sh release    # build, zip and publish as GitHub release v<VERSION>
```

To ship an update: raise the number in `VERSION`, commit, run `./build.sh release`.

Playback uses [MPVKit](https://github.com/mpvkit/MPVKit) (libmpv, LGPL build).
