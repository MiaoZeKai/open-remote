<p align="center">
  <img src="packages/openremote_ui/assets/brand/mark.png" width="88" alt="OpenRemote logo">
</p>

<h1 align="center">OpenRemote</h1>

<p align="center">
  Control your computers from anywhere. Pair directly on your local network, or run your own server.
</p>

<p align="center">
  <a href="https://github.com/pepedd864/open-remote-releases/releases/latest"><img src="https://img.shields.io/github/v/release/pepedd864/open-remote-releases?label=release" alt="Latest release"></a>
  <a href="https://github.com/pepedd864/open-remote/actions/workflows/ci.yml"><img src="https://github.com/pepedd864/open-remote/actions/workflows/ci.yml/badge.svg" alt="CI status"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--only-blue" alt="License: GPL-3.0-only"></a>
</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="https://github.com/pepedd864/open-remote-releases/releases/latest">Download</a> ·
  <a href="#getting-started">Getting started</a> ·
  <a href="#self-hosting">Self-hosting</a> ·
  <a href="#building-from-source">Building</a> ·
  <a href="#contributing">Contributing</a>
</p>

<p align="center">QQ group (mainly in Chinese): <strong>1097100424</strong></p>

![The device page on a computer, with the same devices listed on a phone](assets/screenshots/en/hero.webp)

OpenRemote is an open-source remote desktop for macOS, Windows, Linux, Android, iOS and the web. Two devices on the same network can pair and connect without an account or a server. To reach your computers from elsewhere, host the server yourself.

> [!NOTE]
> OpenRemote is under active development and has not reached 1.0. Update both devices together where you can. The interface is available in English and Chinese.

> [!WARNING]
> **Security notice: remote access gives the other side control of your computer. Read this before you start.**
>
> - **Download only from the official source.** Installers are published only at [open-remote-releases](https://github.com/pepedd864/open-remote-releases/releases/latest) and on our official [CNB mirror](https://cnb.cool/openremote-app/open-remote-release/-/releases). Do not install copies from chat groups, file-sharing sites or other people. They may contain a backdoor.
> - **Always use HTTPS when self-hosting.** HTTP sends passwords and sign-in tokens in plain text. Anyone on the same network may capture them and take over your devices. Use HTTP only for local testing, and do not patch out the client's restriction.
> - **Do not use a stranger's server.** Its administrator can see your account, devices and connection records. A malicious server may also impersonate your devices.
> - **Never let a stranger control your device.** Anyone claiming to be support, the police or your bank who asks you to install software, share a code or approve a pairing may be a scammer.
> - **Pair only with devices you trust.** A paired device can control the desktop, read and write files, and use the terminal. If a device is lost or given away, unpair it and remove it from your account immediately.
> - **Protect your server.** Use strong passwords and two-factor authentication, keep `.env` and secrets private, and keep the server and clients up to date.
> - **Control only devices you are authorized to use.** Accessing or monitoring someone else's device without consent may be illegal.

> [!WARNING]
> **安全提示：远程控制权限等于把电脑交给对方，请先读完再使用。**
>
> - **只从官方渠道下载。** 安装包只在 [open-remote-releases](https://github.com/pepedd864/open-remote-releases/releases/latest) 和官方国内镜像 [CNB](https://cnb.cool/openremote-app/open-remote-release/-/releases) 发布。不要安装群文件、网盘或他人转发的安装包，它们可能被植入后门。
> - **自建服务必须使用 HTTPS。** HTTP 会明文传输密码和登录凭证，同一网络里的人可能截获并控制你的设备。HTTP 只用于本机调试，不要为了省事改掉客户端的限制。
> - **不要使用陌生人提供的服务器。** 服务器管理员能看到账号、设备和连接记录，恶意服务器还可能冒充你的设备。
> - **不要让陌生人远程控制。** 自称客服、警察或银行人员，要求你安装软件、提供验证码或确认配对的，都可能是诈骗。
> - **只配对自己信任的设备。** 配对后对方可以直接控制桌面、读写文件和使用终端。设备丢失或转让后，请立即取消配对并移出账号。
> - **保管好服务器。** 使用强密码并开启两步验证，不要公开 `.env` 和密钥，及时更新服务端和客户端。
> - **只控制你有权使用的设备。** 未经同意控制或监视他人设备可能违法。

## Features

**Remote desktop**

- Native screen capture with hardware encoding and decoding. H.264, H.265 and AV1 are negotiated according to what both devices support, and you can choose the encoder and decoder yourself.
- Fit the picture to the window or show it at actual size. A resolution you pick by hand stays put when the network slows down.
- The last frame stays on screen while a dropped connection recovers.
- Direct connections whenever the network allows, with automatic fallback to your relay. If a connection fails, the app explains why.
- Multiple monitors, separate windows for individual remote apps, and virtual displays for computers without a screen.
- System audio, clipboard sync and remote microphone.

**Beyond the desktop**

- File transfer between your devices.
- Remote terminal sessions that keep running after you disconnect.
- Port mapping to reach services on a remote machine.
- Remote assistance with a device ID and verification code.
- Use another device as a wireless second display.

**Made for phones and tablets**

- Direct touch or pointer mode, with an on-screen mouse and keyboard.
- Custom key layouts, including a WASD preset for games.
- Control a Windows computer with a game controller connected to your phone. A test page shows every button and stick.
- External keyboard and mouse support.

**Under your control**

- Paired LAN devices and verified devices bound to the same account can connect without a prompt. Remote assistance still requires approval.
- Hide the remote screen while you work and lock it when you leave.
- On Windows, the system helper lets you operate the lock screen, sign-in screen and administrator prompts remotely.
- Self-hosted accounts, signaling and relay, with a web admin console.

Available features depend on the two platforms involved. See [Platform support](#platform-support).

## Screenshots

<table>
  <tr>
    <td width="50%"><img src="assets/screenshots/en/desktop-session.webp" alt="A remote session on macOS with the control centre open"></td>
    <td width="50%"><img src="assets/screenshots/en/desktop-files.webp" alt="Transferring files between two computers"></td>
  </tr>
  <tr>
    <td align="center">Remote session</td>
    <td align="center">File transfer</td>
  </tr>
  <tr>
    <td width="50%"><img src="assets/screenshots/en/desktop-lan-pairing.webp" alt="Pairing with a nearby device on the local network"></td>
    <td width="50%"><img src="assets/screenshots/en/desktop-assistance.webp" alt="Remote assistance with a device ID and verification code"></td>
  </tr>
  <tr>
    <td align="center">LAN pairing</td>
    <td align="center">Remote assistance</td>
  </tr>
</table>

<table>
  <tr>
    <td width="25%"><img src="assets/screenshots/en/phone-devices.webp" alt="Device list on a phone"></td>
    <td width="25%"><img src="assets/screenshots/en/phone-session-menu.webp" alt="Session menu on a phone"></td>
    <td width="25%"><img src="assets/screenshots/en/phone-key-editor.webp" alt="Key layout editor on a phone"></td>
    <td width="25%"><img src="assets/screenshots/en/phone-gamepad.webp" alt="Controller test page on a phone"></td>
  </tr>
  <tr>
    <td align="center">Devices</td>
    <td align="center">Session menu</td>
    <td align="center">Layout editor</td>
    <td align="center">Controller test</td>
  </tr>
</table>

![A phone in landscape with the WASD layout](assets/screenshots/en/phone-game-keys.webp)

<sub>Desktop screenshots come from the macOS app. Phone screenshots come from the full app in the iOS Simulator. Device names, codes and files are examples, and session pictures use the built-in offline demo.</sub>

## Platform support

| Platform | Control other devices | Be controlled | Package |
| --- | :---: | :---: | --- |
| macOS 12 or later | ✅ | ✅ | Apple silicon `.dmg` or `.zip` |
| Windows | ✅ | ✅ | x64 installer or portable `.zip` |
| Linux | ✅ | ✅ X11 only | x64 `.deb` |
| Android 7.0 or later | ✅ | — | APK |
| iOS / iPadOS 15 or later | ✅ | — | Unsigned IPA, requires your own signing |
| Web | ✅ | — | Served by your own server |

The controller feature works from Android, iPhone and iPad to Windows. The computer needs a controller driver, which the app offers to install.

Linux is the newest desktop platform and has had less testing than macOS and Windows.

## Getting started

### Install

Download the package for your platform from [Releases](https://github.com/pepedd864/open-remote-releases/releases/latest). In-app updates pick a source that works.

If GitHub is slow from mainland China, download the latest version from our official [CNB mirror](https://cnb.cool/openremote-app/open-remote-release/-/releases): [Windows installer](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-windows-x64-setup.exe) · [macOS DMG](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-macos-arm64.dmg) · [Linux deb](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-linux-x64.deb) · [Android APK](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-android.apk)

On macOS, you can also use Homebrew:

```sh
brew tap pepedd864/open-remote https://github.com/pepedd864/open-remote-releases.git
brew install --cask open-remote
```

The Windows installer needs administrator approval and installs the system helper by default. Clear the checkbox if you do not want it.

### Connect on your local network

No account or server is needed.

1. Open OpenRemote on both devices and allow local network access.
2. Choose **LAN pairing** and select the computer you want to control. On Linux, or if the computer is not listed, enter its address manually.
3. Check that both devices show the same six digits, then confirm on each.
4. On the computer being controlled, grant the screen recording and input permissions requested by the system.

Pairing grants desktop, file and terminal access without further approval, even after signing out. Only pair devices you trust. To revoke access, open device information and unpair at the bottom. Disabling discovery keeps existing pairings.

### Connect over an overlay network

If both devices have joined the same overlay network, they can pair directly. No OpenRemote account or server is needed.

1. On the computer being controlled, open **LAN pairing → Pairing code and address** and switch to its overlay network address.
2. On the other device, choose **Enter host address** and type that address and port, or scan the code with your phone.
3. Check the six digits and confirm on both devices.

Overlay networks do not carry device discovery, so the computer will not appear under nearby devices. Once paired, it stays in your device list and the app picks the address that works.

Pairing over a public IP address is off by default. The switch is under **Settings → Security** on the computer being controlled. Turning it on may expose the pairing port to the internet, so enable it only when you need it.

### Connect from anywhere

[Set up a server](#self-hosting), enter its address in OpenRemote on each device and sign in to the same account. Your computers then appear in the device list.

Released apps come with a server address filled in. That server handles sign-in and signaling but provides no relay, so it only works when the two devices can connect directly. Host your own server for a relay and full control of your data.

## Self-hosting

The server handles accounts, the device list and signaling. A separate TURN relay carries traffic only when a direct connection is not possible.

For direct connections only, set `DISABLE_RELAY=true` in `.env` or pass `-disable-relay`. This is a startup-level hard switch: STUN stays available, the server never issues TURN credentials, and it tells the viewer when a direct connection fails. Do not combine this with `-relay-only`.

When TURN is configured and `-disable-relay` is off, administrators can choose a runtime relay policy under `/admin` → **Config** (stored in `relay-policy.json`, preserved across restarts, audited): **auto** (default, direct first with TURN fallback), **whitelist** (only listed accounts may use TURN; others and accountless sessions stay direct-only), **blacklist** (listed accounts stay direct-only, including either peer in remote assistance), or **disabled** (turn off TURN without restarting). Deleting an account removes it from the list automatically.

You need a Linux host with Docker, a public IPv4 address, and two domain names pointing to it: one for the server and one for the relay.

```sh
git clone https://github.com/pepedd864/open-remote.git
cd open-remote/deploy
cp .env.example .env

docker build -t open-remote ..
# Run the next command twice, once per secret.
docker run --rm open-remote generate-secret
```

Edit `.env` with your domains, public IP address, the two secrets, and SMTP settings for account verification emails. Then start the services:

```sh
docker compose up -d --build
```

Open these ports in your firewall:

| Port | Protocol | Used for |
| --- | --- | --- |
| 80, 443 | TCP | HTTPS and certificates |
| 3478 | TCP and UDP | STUN / TURN |
| 49160–49259 | UDP | Relayed traffic |

The admin console is at `https://<your-domain>/admin`. List administrator emails in `OPENREMOTE_ADMIN_EMAILS`. Administrators must turn on two-step verification in the app first.

Upgrading from an older server? Settings now use the `OPENREMOTE_` prefix and the old names are no longer read. Rename them to match [`.env.example`](deploy/.env.example) and keep their values.

By default the server accepts up to 1024 accounts and 1024 long-lived connections. Change this with `MAX_ACCOUNTS` and `MAX_CONNECTIONS` in `.env`. A single account or public IP address can use at most a quarter of the connections.

The server records source IP addresses for sign-ins and connections. Audit records are kept for 90 days by default. Tell your users about this if you run a server for other people.

Account wallpaper thumbnail uploads are off by default. Administrators can enable them under Settings in `/admin` after informing users and obtaining consent. When disabled, the server ignores new uploads. Existing thumbnails can still be viewed or deleted. The client only reads wallpaper for account uploads when the server explicitly allows it. Thumbnail sharing between paired LAN devices is independent of this setting.

### Optional web client

By default the server shows a status page at `/`. The admin console at `/admin` works independently. To serve the browser client, run these commands from the repository root with Flutter installed.

```sh
(cd apps/openremote && flutter pub get --enforce-lockfile)
./scripts/build-web.sh
test -s .build/web/index.html
```

If you build elsewhere, copy the contents of `.build/web/` into the same directory on the Docker host. In [deploy/compose.yaml](deploy/compose.yaml), add the two lines marked `+` to the existing `signal` command and volumes. Omit the diff markers and keep the existing options and account volume.

```diff
       - -account-dir=/var/lib/open-remote/accounts
+      - -flutter-web-dir=/srv/openremote/web
       - -relay-video-kbps=${RELAY_VIDEO_KBPS:-0}
@@
     volumes:
       - account_data:/var/lib/open-remote
+      - ../.build/web:/srv/openremote/web:ro
     restart: unless-stopped
```

```sh
cd deploy
docker compose config --quiet
docker compose up -d --build
```

Open `https://<your-domain>/` and check that the client loads. It uses the same server automatically. If startup fails, check that the container can read `.build/web/index.html` through the mount at `/srv/openremote/web/index.html`.

## Security

- Media and data travel over WebRTC, encrypted with DTLS and SRTP between the two devices. The relay forwards encrypted packets.
- For account connections, the signaling server helps the devices establish trust. Only use a server run by someone you trust.
- Upgrading keeps existing pairings and account bindings and retires per-connection prompts for trusted devices. Review both lists and revoke each access path separately. Account access without a prompt requires an updated server and host.

Please report suspected vulnerabilities privately, as described in [SECURITY.md](SECURITY.md).

## Command line

The desktop app includes the `open-remote` command. On macOS and Windows, enable it in **Settings → General → Command-line tool**, then open a new terminal. On Linux, use `/opt/openremote/open-remote` for the installed desktop package.

```sh
open-remote ctl devices
open-remote ctl connect "Mac mini"
open-remote ctl screenshot -o screen.png
open-remote ctl disconnect
```

Run `open-remote ctl -h` for the full list. The app must be running.

## How it works

```mermaid
flowchart LR
  V[Controlling device] <-->|Signaling| S[Your server]
  S <-->|Signaling| H[Controlled computer]
  V <==>|Direct WebRTC connection| H
  V <-.->|Fallback| R[TURN relay]
  R <-.-> H
```

On a local network, paired devices exchange signaling directly and need neither the server nor the relay.

The apps are built with Flutter, using native Swift, C++ and Kotlin code for capture, encoding, rendering and input. The transport and server are written in Go on top of [Pion WebRTC](https://github.com/pion/webrtc).

| Path | Contents |
| --- | --- |
| [`apps/openremote`](apps/openremote) | Client app for all platforms |
| [`packages/openremote_native`](packages/openremote_native) | Native capture, codecs, rendering and input |
| [`packages/openremote_ui`](packages/openremote_ui) | Design system and shared components |
| [`packages/openremote_client`](packages/openremote_client) | Dart client for the server API |
| [`cmd`](cmd), [`internal`](internal) | Go server, relay, transport and command line |
| [`deploy`](deploy) | Docker Compose and Linux service examples |

## Building from source

Install [Go](https://go.dev/dl/) (version in [`go.mod`](go.mod)), [Flutter](https://docs.flutter.dev/get-started/install) (Dart version in [`pubspec.yaml`](apps/openremote/pubspec.yaml)) and your platform's native toolchain.

Start a local server at `http://127.0.0.1:8080`:

```sh
go run ./cmd/open-remote signal -account-dir .build/accounts
```

For the macOS client, open another terminal at the repository root.

```sh
cd apps/openremote
flutter pub get --enforce-lockfile
flutter run -d macos
```

**Windows x64** requires a separate Go helper for remote sessions. Run `go build -o .build/open-remote-windows.exe ./cmd/open-remote` from the repository root on Windows before `flutter run -d windows` in `apps/openremote`.

See the [platform build guide](docs/BUILD.md) for Windows and Linux FFmpeg SDKs, mobile core libraries, web builds and test setup. After fetching dependencies, run `go test ./...` and `./scripts/test-packages.sh` from the root, then `flutter test --no-pub` from `apps/openremote`.

## Contributing

Bug reports, feature ideas and pull requests are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) before you start. For larger changes, open an issue first so the approach can be discussed.

You can open an issue from **Help & feedback** in the app menu, or in **Me** on a phone. When reporting a bug, include the app version and operating system of both devices. Remove device IDs, codes and private content from screenshots and logs.

## License

The original portions of OpenRemote are licensed under the [GNU General Public License, version 3 only](LICENSE) (GPL-3.0-only). Commercial use, modification and redistribution are permitted. Earlier copies retain the terms under which they were received.

Preserve copyright notices and the author attribution specified in [NOTICE](NOTICE). When distributing a modified version, mark changes and dates and license the entire covered work under GPLv3. When distributing binaries, provide complete Corresponding Source for the actual build under section 6. Network interaction alone, without transfer of a copy, does not trigger this requirement. Assess code delivered to browsers separately. See the [redistribution checklist](docs/open-source-release.md).

The apps use your system fonts. The web client includes a reduced Noto Sans SC, and the terminal includes JetBrains Mono, both under OFL-1.1. Third-party components keep their own licenses. See [THIRD_PARTY.md](THIRD_PARTY.md).
