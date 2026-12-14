<p align="center"><img src="docs/assets/vela.png" width="96" alt="Vela companion"></p>

# Vela

**Keeping watch. Keeping you connected.**

A desktop companion for macOS 26+: keep your Mac awake, watch local coding agents, and reconnect to your desktop remotely.

[Download](https://aiomni.github.io/vela/) · [Chinese version](README.zh-CN.md) · [Advanced guide](docs/advanced.md) · [Build and development](docs/development.md)

## Get started

1. Download the DMG, open it, and drag **Vela** to **Applications**. Current release downloads support Apple silicon.
2. Open Vela. The companion appears on your desktop; its icon also appears in the menu bar. Keep-awake starts **off**.
3. Hover over the companion and click the power button to keep your Mac awake. Click it again to stop.

Choose your language in **Settings → General → Language**. English is the default. Change launch-at-login on the same page, and Light / Dark / Auto appearance in **Settings → Appearance**.

## Meet your companion

<img src="docs/assets/companion-toolbar.png" width="420" alt="Vela companion with its five-button hover toolbar">

**Hover to show the toolbar.** Its five buttons, from left to right:

| Button | What it does |
| --- | --- |
| Power | Turn manual keep-awake on or off. |
| Agent | Toggle automatic keep-awake for monitored coding agents. |
| Mode | The sun keeps the display awake. The moon lets the display sleep while the Mac runs. The laptop keeps the Mac running with the lid closed. |
| Blackout | Start a five-second countdown to disconnect physical displays. Press **Esc** to cancel. |
| Settings | Open Vela settings. |

**Click to say hello; drag to move.** Drag to the left or right screen edge to tuck the companion away. Hover over the peeking edge to bring it back out.

**Right-click for more actions:** choose an **Expression**, dock or undock at the screen edge, or **Hide companion**. Choose **Automatic** in Expression to resume automatic moods.

<img src="docs/assets/companion-menu.en.png" width="360" alt="Companion right-click menu with keep-awake, Settings, Expression, edge docking, and Hide companion">

In **Settings → Appearance → Icon theme**, preview all seven icons and choose **Spatial**, **Outline** (default), **Codex**, **Duotone**, or **Pixel**. The toolbar and mode picker update immediately. Vela remembers your selection.

**Appearance** also controls the companion’s shape, size, colors, effects, and toolbar position (**Below**, **Left**, or **Right**). Turn off screen-edge snapping there if you prefer free placement.

Hiding the companion leaves keep-awake and remote access running. Bring it back with **Show companion** in the menu bar.

## Use the menu bar

Click the Vela icon at the top of your screen to access the main controls, even when the companion is hidden.

<img src="docs/assets/menu-bar.en.png" width="380" alt="Vela menu bar menu with keep-awake, companion visibility, Agent watch, modes, blackout, Settings, updates, and Quit">

Menu labels follow the current state; unavailable actions appear gray.

- **Turn on/off keep-awake** controls the manual session; **Show/Hide companion** controls only the character.
- **Agent detection** chooses when a monitored agent counts as active. **Keep-awake mode** chooses what stays awake.
- **Settings…**, **Check for Updates…**, and **Quit Vela** are at the bottom. Quit ends Vela's keep-awake sessions and remote access.

## Keep your Mac awake

Choose a mode from the toolbar or **Keep-awake mode** in the menu bar:

| Mode | Use it when… |
| --- | --- |
| Keep display awake | You want the screen to stay on. |
| Allow display sleep, keep system running | A task should continue while the screen sleeps. |
| Keep running with lid closed | A Mac laptop should continue working with its lid closed; administrator approval is required. |

Click the Vela icon in the menu bar or right-click the companion. Under **Keep awake for**, choose **30 minutes**, **1, 2, 4, 8, 14, or 24 hours**, or **Indefinitely**. Manual keep-awake starts immediately in the current mode. Choosing a duration again restarts the timer. Keyboard and mouse activity won’t reset it.

Your choice applies only to this session. The power button still uses the duration and idle countdown saved in **Settings → Awake**. The default shortcut is **⌃⌥⌘K**. You can change it or assign more actions in **Settings → Shortcuts**. Manual keep-awake does not resume after relaunch.

In **Settings → Shortcuts → Hot corners**, choose **Disconnect physical displays** for any unused corner. Each corner defaults to **None** and applies to every display. Pause in the corner for half a second to start the countdown. Move outside the 24 × 24 point corner area to cancel the countdown or wake the displays using your selected recovery mode. Dragging skips activation. macOS assignments take priority.

For coding tasks, turn on **Agent watch** and choose agents in **Settings → Watch**. Vela keeps the Mac awake during detected work and the idle grace period. For tasks that spend long periods waiting, choose process-presence detection. Only agents running locally as your user are detected. Clicking Power switches to manual keep-awake.

## Connect from another device

1. On the host Mac, open **Settings → Remote**, choose authentication, and enable remote access. A custom password needs at least 10 characters.
2. Grant **Screen Recording** and remote input access: **Device Control and Data Access** on macOS 27+, or **Accessibility** on macOS 26. Grant Local Network access if requested.
3. On another Mac, install Vela and open **Vela Connect** from **Settings → Remote**, or use a WebRTC browser on your controller device. If the host lists several addresses, select one reachable from the controller and click **Copy address**. Enter that address on the controller. Compare the certificate fingerprint before trusting it; browser users should follow the [certificate setup](docs/advanced.md#connect-remotely) first.
4. Sign in, choose a display, and control the Mac. One controller can connect at a time.

Vela Connect lists successful LAN and VPN sign-ins under **Recent devices**. Select **Remember this device for 30 days** when entering a password to enable **Quick connect**. The Mac’s Keychain holds the revocable credential. Vela Connect never saves the password. Use the device’s **…** menu to forget it.

Select the sliders button or press **⌘,** to open settings in the connection or session window. The toolbar keeps display selection and zoom within reach. Choose **[Immersive control](docs/advanced.md#immersive-control)** for full-screen keyboard and pointer control. Compatible Macs also forward continuous horizontal and vertical trackpad swipes. Hover over the top center of the picture for settings or **Exit immersive control**. Opening settings pauses remote input until you choose **Resume immersive control**. Press **⌃⌥Esc** to exit at any time. The connection stays open.

Use a reachable LAN or VPN address. For access over the internet, see [self-hosted setup](self-host/cloudflare/README.md). Remote access requires Vela to be running in a logged-in session; it does not provide first login after boot or FileVault access. Audio, file transfer, and clipboard sync are not supported.

For viewing controls, touch gestures, virtual displays, and remembered sign-in, see the [advanced guide](docs/advanced.md).

## Turn off physical screens

Choose **Disconnect physical displays** in the menu bar or click the companion's blackout button. Grant **Input Monitoring** in **Settings → Awake** first. After the five-second countdown, the physical screens disconnect while the Mac keeps running. Use the Mac's keyboard, mouse, or trackpad to begin restoring them.

Before starting, choose the recovery behavior in **Settings → Awake → When restoring physical displays**: show the desktop, the macOS lock screen, or the Vela Privacy Screen. The desktop is the default. The Vela Privacy Screen uses Touch ID or your Mac login password to restore the screens; it is an application cover. Choose the **macOS lock screen** when you need system-level locking. See [display recovery details](docs/advanced.md#everyday-use) before unattended use.

## Quick answers

- **The companion disappeared.** Choose **Show companion** in the menu bar; check either screen edge if it is tucked away.
- **A permission is missing.** Open **Settings → Awake** for Input Monitoring, or **Settings → Remote** for screen capture and remote input. Follow macOS's quit/reopen instructions if shown.
- **How do I update?** Choose **Check for Updates…** in the menu bar, then **Install and Restart** when available. Run Vela from Applications. Tagged prereleases can update to the stable release with the same version number. Updating disconnects remote sessions. Manual keep-awake stays off after restart. [Update details](docs/advanced.md#updates).
- **Need advanced setup or build instructions?** See the [advanced guide](docs/advanced.md), [development guide](docs/development.md), and [live testing notes](TESTING.txt).

Companion artwork provenance and usage restrictions are preserved in [ThirdPartyNotices.txt](Resources/ThirdPartyNotices.txt).
