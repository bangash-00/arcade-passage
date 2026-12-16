<p align="center">
  <img src="Resources/AppIcon.png" alt="Arcade Passage icon" width="112">
</p>

<h1 align="center">Arcade Passage</h1>

<p align="center">A native macOS launcher for Windows games on Apple Silicon.</p>

Arcade Passage gives your Windows games a library of their own on your Mac. Add a game's executable, choose **Play**, and the launcher starts it in a dedicated Wine profile. The initial focus is offline DirectX 10 and 11 games.

## Get started

Arcade Passage targets **macOS 14 or later on Apple Silicon**. It needs Rosetta 2 to run the Intel Wine runtime. The verified configuration is an **M1 Pro MacBook Pro on macOS 27.2.1**. Compatibility varies by game and other Mac configurations still need testing.

A notarized download will be listed under [GitHub Releases](https://github.com/bangash-00/arcade-passage/releases) when available. You can [build the app from source](#build-from-source) in the meantime.

1. Unzip the macOS release and open **Arcade Passage.app** in Finder.
2. Let the app download and verify Wine and DXVK. The first setup uses about **220 MiB** of downloads and provides progress, **Cancel**, and **Retry** controls. If macOS asks for Rosetta, use **Open Rosetta Installer** and follow Apple's prompt.
3. Choose **Add Game…**, select the game's Windows `.exe`, and choose **Play**. Keep the rest of the game's files with the executable. Use **Choose…** to set its installation root if the executable is in a subfolder.

The installed app handles runtime setup without Homebrew, Xcode, or Terminal commands. [Apple's guide to installing Rosetta](https://support.apple.com/102527)

## Compatibility and saves

- **Game compatibility.** Start with offline DirectX 10 or 11 games that can launch from their own executable. Games that require a store launcher, DRM, anti-cheat, online services, or write access to their installation folder may fail. DirectX 12 compatibility is unverified.
- **Troubleshooting.** Open **Launch Log** after a failed launch. For a Unity game, **Force Direct3D 11** can help if the game selects another graphics API.
- **Profiles and backups.** Each executable has its own Wine profile. Arcade Passage retains the original storage location at `~/Library/Application Support/Windows Game Launcher/Games` across app updates. Keep the executable path stable and back up the `Games` folder while games are closed.

## Build from source

Select an Xcode installation with the macOS SDK. The local release was built with Xcode 27.3.

```sh
./build.sh
open "dist/Arcade Passage.app"
```

Run `./release.sh` to build a local, ad hoc–signed ZIP and SHA-256 file in `dist/`. An optional first argument selects a different output directory. The package contains the app and its notices. Supply your own game files.

For a distribution build, use a **Developer ID Application** certificate and a `notarytool` keychain profile. The script signs the app, submits it to Apple, staples the ticket, and verifies the extracted ZIP. [Apple's notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution/)

```sh
SIGN_IDENTITY='Developer ID Application: Name (TEAMID)' \
NOTARY_PROFILE='arcade-passage' ./release.sh
```

## Runtime and verification

The launcher fetches [Wine Staging 11.23](https://github.com/Gcenx/macOS_Wine_builds/releases/tag/11.23) and the [DXVK-macOS 1.10.3-20230507 builtin repack](https://github.com/Gcenx/DXVK-macOS/releases/tag/v1.10.3-20230507-repack) from their maintainers. It checks pinned SHA-256 hashes before extraction and reuses the completed install. See [third-party notices](THIRD_PARTY_NOTICES.md) for component credits and terms.

Local testing covered first-run setup with Downloads access denied, cancelling and retrying a live download, launching Windows Notepad and a Direct3D 11 hardware test in separate profiles, and reusing the runtime and test save after restarting. Launches used macOS LaunchServices. The graphical picker, the missing-Rosetta prompt, and Gatekeeper acceptance of a notarized ZIP remain unverified.

For a compatibility report, include the game and version, Mac chip, macOS version, and the relevant lines from **Launch Log**.
