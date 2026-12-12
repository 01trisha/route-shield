<div align="center">
  <img src="assets/route-shield.png" width="88" height="88" alt="Route Shield icon">
  <h1>Route Shield</h1>
  <p>See your public IP, get notified when it changes, and choose which apps to close.</p>
  <p><a href="README.md">Русский</a> · <strong>English</strong></p>
  <p><a href="https://github.com/01trisha/route-shield/releases/latest">Download for macOS</a> · <a href="https://github.com/01trisha/route-shield/releases/tag/windows-v2.1.1-beta.1">Windows (beta)</a> · <a href="#installation">Installation</a></p>
</div>

## What it does

- **Shows your connection.** See your public IPv4 and IPv6 addresses and their countries in the macOS menu bar or Windows system tray. The menu also shows the last IP change and which apps are running.
- **Checks your IP before launch.** Open an app from Route Shield or one of its shortcuts to review the connection first.
- **Notifies you when your IP changes.** Choose to see the new address, its country, or both.
- **Closes selected apps.** Set separate rules for IP changes and sleep, with per-app options. Safe closing gives apps a chance to save their work, while emergency closing ends processes faster. Closing works even for apps launched directly.

## What it looks like

<table>
  <tr>
    <th width="50%">Route Shield menu</th>
    <th width="50%">Settings</th>
  </tr>
  <tr>
    <td align="center"><img src="assets/screenshots/en-menu.png" width="242" alt="Route Shield menu with test IP addresses and app status indicators"></td>
    <td align="center"><img src="assets/screenshots/en-settings.png" width="376" alt="Version 2.1.1 settings with cards for updates, language, startup and app closing"></td>
  </tr>
  <tr>
    <th>Adding apps</th>
    <th>Checking before launch</th>
  </tr>
  <tr>
    <td align="center"><img src="assets/screenshots/en-add-apps.png" width="376" alt="Adding ChatGPT, Claude, Gemini and VS Code"></td>
    <td align="center"><img src="assets/screenshots/en-before-opening.png" width="376" alt="Checking the country and public IP addresses before opening Claude"></td>
  </tr>
</table>

Screenshots show Route Shield 2.1.1 on macOS with test addresses and a demo app list.

## How it works

1. Open Route Shield and add apps by dragging them in or picking their files. To check the connection before launch, use the Route Shield menu or its Dock or Windows desktop shortcuts.
2. Route Shield checks the public IPv4 and IPv6 addresses when the network changes and at intervals in the background. It uses ipify and ifconfig.me for the addresses and Country.is for the country lookup.
3. Once Route Shield confirms an IP change, it applies the actions you enabled in Settings. It can notify you and close the selected apps.

With VPN split tunneling, Route Shield and the selected app may use different public addresses.

## Installation

### macOS

1. Download the universal DMG from **Assets** in the [macOS release](https://github.com/01trisha/route-shield/releases/latest).
2. Open it and drag **Route Shield.app** into **Applications**. If you downloaded the ZIP, extract it and move the app there manually.
3. Open Route Shield from **Applications**. Its icon appears in the menu bar.

> [!NOTE]
> The build is not notarized by Apple. If macOS cannot verify the developer, open **System Settings → Privacy & Security** after the first launch attempt and select **Open Anyway** if available. [Apple Support](https://support.apple.com/en-us/102445#openanyway)

<details>
<summary>Install the macOS version from source</summary>

You need Git and the Xcode Command Line Tools. If the tools are missing, run `xcode-select --install`.

```sh
git clone https://github.com/01trisha/route-shield.git
cd route-shield
./install.sh
```

</details>

### Windows

1. Download the `*-Setup.exe` installer or the ZIP from **Assets** in the [Windows beta release](https://github.com/01trisha/route-shield/releases/tag/windows-v2.1.1-beta.1).
2. Run the installer or extract the entire ZIP and open `RouteShield.exe`. .NET is included. The icon appears in the notification area near the clock.

## Supported platforms

| Platform | Status |
| --- | --- |
| macOS 13 Ventura or later, Apple silicon and Intel | Stable |
| Windows 11 x64 | Beta |
