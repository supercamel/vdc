<div align="center">
  <img src="images/org.vdc.client.png" width="92" alt="VDC">
  <h1>VDC · Vibecoded Discord Client</h1>
  <p>An unofficial desktop client for Discord on Linux and Windows.</p>
  <p><a href="https://github.com/supercamel/vdc/releases/latest"><strong>Download VDC</strong></a> · <a href="docs/guide.md">User guide</a> · <a href="docs/development.md">Build from source</a></p>
</div>

![VDC layout showing a conversation, channels and the server strip](docs/vdc-layout.png)

## Keep your conversation in view

**VDC layout** puts servers along the top and gives channels, your inbox and
the member list a shared sidebar. Check a mention or find a friend without
covering the conversation you're reading.

Prefer servers down the left? Press **Ctrl+Shift+L** to switch to **Official
layout**. Your draft and current channel stay open.

## Get VDC

| Platform | Download | How to start |
| --- | --- | --- |
| Windows x64 | [Installer](https://github.com/supercamel/vdc/releases/latest/download/VDC-Setup.exe) | Run the installer and open VDC from Start. |
| Linux x86-64 | [AppImage](https://github.com/supercamel/vdc/releases/latest/download/VDC-x86_64.AppImage) | Allow the file to run as a program, then open it. |
| Linux ARM64 | [AppImage](https://github.com/supercamel/vdc/releases/latest/download/VDC-aarch64.AppImage) | Allow the file to run as a program, then open it. |

Sign in with your Discord email and password. VDC supports authenticator
codes. See [sign-in help](docs/guide.md#signing-in) for current limitations.

Version 0.1.2 bundles the media and tray components for both platforms.
You can use voice and video without installing Python or a codec pack.
[Upgrading from 0.1.0](docs/guide.md#voice-and-camera) keeps your settings.

## Find your way around

- **Catch up across servers.** Press **Ctrl+I** in VDC layout for mentions,
  DMs and unread channels. Opening the inbox leaves messages unread.
- **Jump back into a chat.** Use **Ctrl+K** to find a channel or DM.
  **Alt+←** and **Alt+→** retrace your recent visits in VDC layout.
- **Send the right reaction.** Type `:` to search emoji, browse animated GIFs
  or save favourites. Open pictures fullscreen and press **Ctrl+S** to save.
- **Join a call.** Check your input level, enable push-to-talk, share your
  camera or watch someone's screen in a separate window.
- **Manage a community.** Right-click a server or member to see the actions
  available to you. Drag channels to reorder them or move them into categories.

![Inbox with mentions, direct messages and recent conversations](docs/vdc-inbox.png)

## Under the hood

VDC uses GTK 4, Libadwaita and SQGI. A local SQLite database keeps cached
messages and per-channel drafts. The [developer guide](docs/development.md)
covers the source launcher, tests and release builds.

VDC is an independent project and is not affiliated with Discord.
