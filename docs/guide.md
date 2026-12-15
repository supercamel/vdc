# Using VDC

## Choose a layout

Open **Settings → Layout** or press **Ctrl+Shift+L** to switch instantly.
The app remembers your choice and keeps the current chat and draft open.

**Official layout** is the default, with servers on the left and members on
the right. **VDC layout** moves servers across the top and gives chat
the rest of the window beside one shared sidebar.

- Scroll over the server icons or use the arrows to browse. Right-click a
  server for its menu. Click the VDC logo to open direct messages.
- Switch between **Channels**, **Inbox** and **People** without leaving
  chat. Voice controls stay beneath the sidebar.
- Press **Ctrl+I** to open the [Inbox](vdc-inbox.png). It groups
  mentions, unread DMs, unread channels and recent conversations. The count
  is the number of unread conversations. Muted channels only appear as
  unread for mentions. Opening the inbox leaves messages unread.
- Use **Alt+Left** and **Alt+Right** to retrace your last 50 visits across
  servers and DMs. History clears when you switch accounts or sign out.

![VDC layout with sample conversations](vdc-layout.png)

### Signing in

The [sign-in screen](vdc-login.png) opens on **Email & Password**, including after **Switch
Account** or **Log Out**. Enter your email or phone number and password.
If Discord requests an authenticator code, enter the six digits from your
authenticator app. **Back to sign in** cancels that challenge.

**Stay signed in on this device** saves the session token in the local SQLite
database. The Token tab stays empty when switching accounts. QR sign-in,
passkeys, SMS, CAPTCHA and extra verification for server actions require the
official Discord client. Signing in there does not sign you in to VDC.

Sending a message converts common faces like `;)` and `:D` to 😉 and 😃.
Use `\;)` to send a literal wink. Inline and fenced code keep the original text.

### System tray

The yellow V icon in the system tray offers **Show VDC**,
**Hide VDC** and **Quit VDC**. Hiding the window keeps calls
running. To make the close button hide it too, enable **Settings → Close
to tray and keep calls running**. If the tray is unavailable, closing the
window exits normally.

Linux uses the desktop’s StatusNotifier host and system Python with
PyGObject and GdkPixbuf. Windows uses `pystray` from the worker dependencies.

### Viewing and saving pictures

Click an attachment or an embedded picture to open it fullscreen without a
window border. Click the image to zoom, use **Fit to screen** to reset it,
and press **Esc** to close. **Save As…** or **Ctrl+S** writes the original
image file, including animation and metadata.

### Voice and camera

Click a voice channel and wait for the controls to light up. The camera button
checks for attached cameras each time you click it. The local preview works
while waiting for another participant. Audio and camera frames are transmitted
only after the [Discord DAVE handshake](https://docs.discord.com/developers/topics/voice-connections).
If the join fails, the voice panel shows the reason. Click the channel to retry.

The Linux voice worker uses system Python 3.11 or newer with PyGObject,
GStreamer, PyNaCl and websockets. On Ubuntu 24.04 the relevant packages are
`python3-gi`, `python3-gst-1.0`, `python3-nacl`, `python3-websockets`,
`python3-pip`, `gstreamer1.0-plugins-base`, `gstreamer1.0-plugins-good` and
`gstreamer1.0-pulseaudio`. The first voice join installs
[`davey` 0.2.1](https://pypi.org/project/davey/0.2.1/) with pip under
`build/<architecture>/voice-py<version>/` if missing. This keeps
dependencies separate for each architecture. Chat starts independently of the worker.

Open **Settings → Microphone & Voice Diagnostics** or click the microphone
status above the call controls. Choose an input and adjust its volume. The
device and volume are saved locally. The meter shows peak and RMS levels after
volume adjustment. **Test Microphone** runs locally for up to 15 seconds while
outside an active voice session. It never saves or plays audio. Close the
window or press **Stop Test** to stop early.

**Push to Talk** is optional. Enable it in the same panel and choose a key
(default **F8**). Hold the key with the main window, microphone panel or
video viewer focused, or press and hold **Hold to Talk** in the call controls.
Releasing it or switching apps closes the microphone while incoming audio
continues. Mute and deafen override push-to-talk. Turning off push-to-talk
restores the open mic when unmuted.

During a call, check the meter and the outgoing encrypted packet count while
speaking. Continuous speech usually gives about 50 packets per second.
These counts confirm local transmission only. The panel also shows server
mute, listen-only status and missing Speak permission.

For optional local diagnostics, launching with `VDC_AUDIO_STATS=1 ./run.sh`
writes packet and playback counts to `~/.cache/pisschord/voice-stats.log`
under the default Linux cache directory. Each voice connection replaces the
log. The 60-second sample starts when encryption is ready or audio arrives.
It contains no audio, account identifiers or connection credentials.

### Watching a webcam or screen

Join the same voice channel, then click **Cam** or **LIVE** beside the
participant's name. The viewer opens in a separate window. Press **F11**
for fullscreen or **Escape** to leave fullscreen and then close the viewer.
Watching does not turn on your camera or start sharing your screen.

The viewer shows one feed at a time at up to 960 × 540 and 15 fps. A
[screen share](https://docs.discord.foundation/topics/voice-connections#connecting-to-streams)
uses a separate media connection, so closing the viewer leaves voice connected.
VP8 works with the standard setup. For H.264 playback on Ubuntu, install
`gstreamer1.0-plugins-bad` and `gstreamer1.0-libav`.

### Sharing a screen

Join voice and click **Share Screen**. On Wayland, select a window or monitor
in the [desktop picker](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.ScreenCast.html).
On Ubuntu this needs `gir1.2-xdp-1.0`, `gstreamer1.0-pipewire` and a working
ScreenCast portal for your desktop. Linux X11 and Windows use **Share Entire
Screen** and start sharing the default screen directly.

**Cancel Sharing** stops setup. **Stop Sharing** ends the stream and leaves
voice and the camera running. The panel distinguishes waiting for viewers
from sending encrypted desktop video. Screen sharing sends video only.

### Windows x86-64 media setup

For voice, camera and desktop sharing, use 64-bit Python 3.12 with the
[Windows GStreamer wheels](https://gstreamer.freedesktop.org/download/).
From the checkout in PowerShell, install the worker dependencies once.

```powershell
python.exe -m pip install -r native/requirements-windows.txt
```

VDC launches `python.exe` from PATH. Set `VDC_PYTHON` to the full
path of your Python executable if you use a separate environment. The worker
uses Direct3D 11 for desktop capture, Media Foundation for the default webcam
and WASAPI for audio.

## Editing servers

Right-click a server and choose **Server Settings**, or click the gear beside its name.
Owners, administrators and members with **Manage Server** can edit the name and
description, plus default notifications and verification level when available.
Use **Upload Icon** or **Change Icon** to preview a square crop of a PNG,
JPEG or GIF. GIF animation is kept on servers that support animated icons.

**Remove** clears the icon and **Undo** restores the original preview.
Only changed fields are saved. If Discord rejects the update, the dialog keeps
your edits for another attempt.

Only the server owner sees **Delete Server…** in Server Settings. Type the
current server name exactly and click **Delete Server** to permanently
delete it for everyone. If Discord requests additional authentication for
deletion, complete the operation in the official client.

### Channel categories

- Choose **⋯ → Create Category** to add a section. Empty categories stay visible to people who can add channels.
- Click **+** next to a category and choose **Text** or **Voice**. You can also choose **⋯ → Create Channel** and pick a category there.
- Drag a channel onto a category heading and confirm **Move Channel**, or right-click the channel and change **Category**. Choose **No Category** to move it to the top level.
- Right-click a category heading to rename it or create a channel inside it.

The app checks **Manage Channels** for the channel and destination. A move keeps
the existing permission overrides unless you select **Sync permissions with category**.
Syncing replaces those overrides and can change who has access.

## Server menu

Right-click a server icon to change notifications, mute the server, filter
channels, manage DM privacy, edit your server profile or copy server details.
**Move to...** offers the top or bottom of the server list and existing
folders. Creating an invite copies a single-use, 24-hour link. Leaving a
server requires confirmation. **Report Server** copies its ID and opens
Discord’s reporting guide after confirmation.

## Server members

The sidebar follows the selected channel. Scroll toward the bottom to load
another page or click **Load more members**. If a request times out, use
**Retry member list**. The list reflects the groups Discord supplies for that
channel, which can omit offline members.

Right-click a one-to-one conversation for the other person’s profile, call,
invite, friend and privacy actions. Right-click a member for their profile, server roles, direct messages, voice
calls, invites and friend requests. Right-click your own name in the member
list or bottom-left panel to change your nickname for the selected server.
Leave the nickname blank to reset it.

**Ignore** collapses messages and silences notifications. **Block** also
blocks the user on Discord. Both options can be undone from the same menu.
**Invite to Server** lets you select a destination and send a single-use
invite in a DM. It expires after 24 hours.

Moderation actions depend on server permissions and role order. Open
**Server Roles** to see assigned roles and any available changes. The menu
also supports nickname changes, a 10-minute timeout, removing a timeout,
kicking and banning. Banning keeps the member’s existing messages.

## GIFs

Click **GIF** beside the emoji picker to browse trending GIFs, search by
keyword or open **Favorites**. Scroll for more results. After the first set,
the picker continues with related searches or trending categories while
Discord has more suggestions. Hover to animate a preview. Stars save GIFs
locally for the signed-in account. Selecting a GIF sends its link immediately
when the composer is empty. If you have a draft, attachment or edit in
progress, it inserts the link for review instead.

GIF attachments play inline and open in the image viewer. Video-backed
GIFs loop silently. Leaving the channel pauses playback.

## Emoji search

Type `:` at the start of a word to see suggestions. Keep typing to search by
name, such as `:wink`, `:fire` or `:thumbsup`. Use ↑ and ↓ to select a match,
then press Tab or Enter to insert it. You can also click a result or finish an
exact name with a second colon, like `:joy:`. Escape closes the list.

Search includes the current server's available custom emoji. A complete name
such as `:PES_Hypers:` resolves when the server has that emoji. Messages,
embeds and reactions display static and animated custom emoji by ID. The bundled
[emoji list and license](src/emoji_data.nut) use Unicode Emoji 15.1 data with
normalized English names and separate skin tone variants omitted.
