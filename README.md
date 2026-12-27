# Schuh Cursor

Schuh Cursor is a native Zig desktop buddy. Its transparent, click-through overlay follows the system pointer across the virtual desktop, including the taskbar. The app renders the cat, keyboard, thread, settings previews and tutorial locally. The executable embeds the icons and nine sound effects.

## Download

Choose your platform from the [latest release](https://github.com/NPSummers/schuh-cursor/releases/latest).

- **Windows x64** — Run the `.exe` directly.
- **macOS 13 or later** — Extract the ZIP and move Schuh Cursor to Applications. The app runs on Intel and Apple Silicon. The build uses an ad hoc signature and is not notarized by Apple.
- **Linux x86-64** — Extract the `.tar.gz` and run `./schuh-cursor-native` in a composited X11 session.

## Build and run

Use Zig 0.16.0. From the repository root, run these commands.

```sh
cd native
zig build test
zig build -Doptimize=ReleaseFast
```

| Platform | Requirements | Launch |
| --- | --- | --- |
| Windows | Win32 desktop | `zig-out\bin\schuh-cursor-native.exe` |
| macOS 13 Ventura or newer | Xcode Command Line Tools and the macOS SDK | `open "zig-out/Schuh Cursor.app"` |
| Linux | Composited X11 session, XInput2, GTK 3 and PulseAudio or PipeWire with PulseAudio compatibility | `./zig-out/bin/schuh-cursor-native` |

On Debian or Ubuntu, install the development packages before building.

```sh
sudo apt install libgtk-3-dev libx11-dev libxi-dev libpulse-dev libpulse-mainloop-glib0 pkg-config
```

On macOS, allow Input Monitoring for the app to react to typing outside its windows. If access is unavailable, it still follows the pointer. Linux uses a small menu window when the desktop has no XEmbed tray. Native Wayland sessions are unsupported.

## Controls

- Left-click the tray icon to show the buddy. Right-click for Settings, visibility, animations, sound, yarn and Quit. On macOS, Control-click also opens the menu.
- Move to lead the cat. Left, right and middle clicks trigger the corresponding paw taps. Scroll to roll. A gentle shake starts a purring turn, and a faster shake can trigger a tumble.
- **Settings → General → Max speed** limits how fast the cat travels, including when catching up across monitors. Choose 100–1,500 pixels per second in steps of 50. The default is 600. Changes take effect immediately and are saved automatically.
- In **Settings → General**, **Sit after** sets how long the pointer must stay idle before the cat sits (1 second to 10 minutes, default 5 seconds). **Sleep after** starts when the cat sits (5 seconds to 10 minutes, default 1 minute). With the defaults the cat begins lying down after 65 seconds of inactivity.
- Once per sit, the cat has a **Pounce chance** (default 30%) to jump at the pointer and hop back without moving or clicking the mouse. If the cat skips the pounce, **Grooming chance** (default 35%) controls whether it washes. Most washes are either a paw and face wash or a turn to lick the coat. One percent of washes are a full turn with a raised hind leg.
- If the cat skips both activities, **Make biscuits** gives it a chance to knead with alternating front paws (default 40%). With the default settings and the cursor in reach, that works out to about 18% of all sits. Each slider runs from 0% to 100%.
- These activities count toward the same sleep timer. Moving the mouse interrupts them. Disabling **Rest** turns off sitting and sleep, and disabling **Follow cursor** prevents pounces. Reduced motion skips spontaneous seated activities.
- Typing brings out the two-button keyboard. It uses physical key positions, so repeated presses on the same side use the same button even when the cat turns. The split on a US keyboard is between 5 and 6, T and Y, G and H, and B and N. Space presses both buttons. The input handler passes only the side to the animation. It does not store typed text. Volume changes trigger a meow and speech bubble.
- Move the pointer to put the keyboard away. The cat waits briefly and stays in place until the keyboard is hidden. The outline slider adjusts the shared border on the keyboard and cat, including a borderless setting.
- Choose **Spawn yarn**, then hold or drag near the ball to have the cat unroll it. Double-click the thread to wind it back up where it ended. **Drag yarn** demonstrates the action. **Reset yarn** starts the rewind. **Hide yarn** clears the ball and thread without hiding the cat, even mid-drag. Use **Spawn yarn** to start fresh.
- Open **Settings** from the tray or launch with `--settings`. Use the sidebar search to find controls across all five categories.
  - **General** adjusts movement speed, both rest timers and the chances for each seated activity. **Replay intro** restarts the app and preserves your other preferences.
  - **Appearance** shows the outline next to its slider and lets you select a demo animation. Choose **Pounce**, **Paw wash**, **Turn to groom**, **Full turn wash** or **Make biscuits** here or from the tray to see them on demand.
  - **Actions** shows each animation beside its switch. Previews remain available when an action is disabled.
  - **Sound** controls the master volume, mute switch and individual effects.
  - **Music** lets you add up to 16 players by name or executable, or pick a suggestion. **Music headphones** and **Keyboard animation** work independently. The keyboard switch also updates **Actions → Typing**.

The overlay lets clicks reach the application underneath it. Use an empty area of the desktop when playing with yarn.

## Music and saved settings

The player list starts empty. Add a player such as Spotify or VLC to start listening for playback changes. When any selected app is playing, the cat puts on grey headphones and wears them through every animation. After a brief pause between tracks, the cat takes them off if playback has stopped. With reduced motion enabled, the headphones appear and disappear immediately.

Schuh Cursor checks playback locally. It does not record audio or collect song titles. Windows uses media sessions and audio meters. Linux uses MPRIS and PulseAudio or PipeWire playback streams. macOS 14.2 and later uses Core Audio activity and player notifications. On older supported macOS versions, Apple Music and Spotify are detected from their next playback notification. A selected browser or another app can also trigger the animation when playing video or other audio.

Settings save automatically, including the player list, switches, selected preview, outline, movement, sleep and sound choices. The file is named `schuh-cursor.preferences` and is stored per user.

| Platform | Default folder |
| --- | --- |
| Windows | `%APPDATA%\Schuh Cursor` |
| macOS | `~/Library/Application Support/Schuh Cursor` |
| Linux | `$XDG_CONFIG_HOME/schuh-cursor` or `~/.config/schuh-cursor` |

## Source and verification

The [native source](native) builds with Zig, platform libraries and the bundled [icons and sound effects](native/assets).

The animation curves drive a continuous skeleton and inverse kinematics. The rasterizer projects the body, coat and face into a premultiplied BGRA surface. The same renderer supplies both the overlay and the Settings previews. The audio mixer uses 44.1 kHz mono PCM decoded from the original sounds.

`zig build test` checks reference poses and movement, input mapping, keyboard, headphone and outline rendering, player selection, pounce targeting, grooming, kneading, sit and sleep timing, tray commands, yarn physics, sound toggles, settings layout and preference storage. Font rendering and antialiasing can vary by platform.
