# DevBoard

A small liquid-glass island that sits in the middle of your Mac's menu bar, level with the clock and the File / Edit menus. It shows your omp agents working, your next class and DayMap tasks, holds files you're moving between apps, captures your screen (screenshots, recordings, instant replay) and keeps an eye on memory.

## The island

- **Compact:** sits inside the menu bar. Shows how many agents are working, then (in order) a running recording, instant replay, or your DayMap headline: the class you're in, the next class within 90 minutes, or the nearest task due in the next two days. Memory used and shelf count are on the right.
- **Hover:** it grows downward into a bar with Agents, School, Files, Monitor, Clips, Screenshot, Record, Save replay and Settings. If the shelf has files, they appear in a strip under the bar, ready to drag out.
- **Drop files:** start dragging files anywhere and the island turns into a drop zone. Drop them and they go on the shelf. Switch apps, hover the island, and drag them back out.
- **Toasts:** saved clips, screenshots, finished agents and DayMap reminders briefly appear in the island. Click one to open it.
- **Right-click:** a menu with more options, including syncing DayMap, hiding the island and quitting.

## Board tabs

| Tab | What it does |
|---|---|
| Agents | A live "screen" for every recent omp session: what it is thinking, which tool it is running, the last output, an activity graph, tokens and cost. Subagents are nested under their parent. Click a card for the full feed and shortcuts to open the project. |
| School | Your classes for today (or the next school day) and this year's DayMap tasks. Upcoming work comes first (due today, next 7 days, next 2 weeks, later), or switch to **By subject**. Overdue and handed-in tasks are folded at the bottom. Click a task to open it in DayMap inside DevBoard. |
| Files | The shelf (drop zone, drag out, double-click to open) and plain-English search through [Rummage](../rummage) ("that receipt from October", "pdfs from last week"). Shows Rummage's filters, snippets and thumbnails. ↑↓ and ⏎ work; results can be dragged out or onto the shelf, and **Open in Rummage** shows the full results page. |
| Monitor | CPU, memory, memory pressure, swap and network graphs. Memory use is grouped by app (Chrome helpers count as Chrome), processes paused by ram-guard are flagged, and you can quit an app in two clicks. |
| Clips | Your screenshots and clips. Pin a clip (right-click, or the pin in the editor) to keep it at the top and under the **Pinned** filter; rename it from the pencil in the editor. The editor trims with the native QuickTime trimmer and has 11 filter presets, exposure/contrast/saturation/warmth sliders, mute, **Download** (a full-size MP4 in ~/Downloads, with your edits), GIF export, copy, share and drag-out. |
| Activity | A report for each day (arrows step back through earlier days): screen time per app and by hour, how many keys and mouse buttons you pressed and which ones, your most-used ⌘/⌃ shortcuts, and a line on a map of where your Mac travelled. |
| Settings | DayMap address and reminders, Rummage folder, screen filter (warm / cool and strength), replay length, quality, frame rate, display, audio, microphone, cursor, compact clip storage, agent window, open at login. |

## Activity

- **Keys and buttons:** a listen-only event tap counts each physical key press (held keys auto-repeating count once), modifier keys, and left / right / middle clicks. It stores how many times each key was pressed, never what you typed or in what order. Counting keys needs **Input Monitoring** (System Settings → Privacy & Security); the Activity tab has a button for it and starts counting as soon as it's allowed. Clicks need no permission.
- **Screen time:** every 2 seconds the frontmost app gets the elapsed time, unless the screen is locked or asleep or there has been no input for 5 minutes.
- **Route:** with **Location** allowed, Core Location (Wi-Fi based on a Mac) adds a point whenever the Mac has moved at least 40 m (or more than the fix's accuracy), and the map joins them into a line. No points are recorded while the lid is closed.
- Each day is saved to `~/Library/Application Support/DevBoard/activity/yyyy-MM-dd.json` every minute, on sleep and on quit. Nothing leaves your Mac.

## Screen filter

**Warm** takes blue (and some green) out of every display, like Night Shift; **Cool** takes out red for a bluer, crisper screen. Choose it in Settings (with a strength slider), from the island's right-click menu, or press ⌥⇧W to switch Off → Warm → Cool. It works by scaling each display's gamma ramp, is reapplied after displays change or wake, and macOS restores normal colours when DevBoard quits.

## File search

The Files tab asks Rummage's local server (`127.0.0.1:47615`) for results. If Rummage isn't running, DevBoard starts it from the folder in Settings (default `~/code/rummage`) with `uv run rummage serve --no-browser`, the same way `Rummage.command` does but without opening a browser tab. It keeps running after DevBoard quits, so later searches are instant. Rummage's folders, index and AI model are unchanged; manage them from Rummage's own page.

## DayMap

DayMap has no public API and signs in through Microsoft, so DevBoard signs in the way your browser does. Click **Sign in to DayMap** (School tab or Settings). A DevBoard window opens your timetable; sign in once. After that, a hidden web view with the same session syncs every 20 minutes, on wake, and when you open the School tab:

- **Tasks** come from `student/assignments.aspx?View=2` ("All for this year", every page of the task grid). The "All" view would also list past year levels' classes.
- **Classes and diary events** come from `DWS/Diary.ashx`, the feed DayMap's timetable page uses, for yesterday through the next three weeks.

Reminders appear in the island once each: a new task when it is posted, a task the afternoon before (3:30 pm) and the morning (7:30 am) it is due, and each class 5 minutes before it starts. Both kinds can be turned off in Settings.

The last sync is cached in `~/Library/Application Support/DevBoard/daymap.json`, so the island has your data straight after launch. Your password is never stored. DayMap's session cookie is kept in `daymap-session.plist` in the same folder (readable only by you) so a relaunch doesn't sign you out. **Sign out** in Settings removes both and clears the DayMap and Microsoft cookies.

## HTML previews

Double-click an `.html` file (or a folder with an `index.html`) on the shelf or in search, or choose **Open in DevBoard**. It opens in a DevBoard browser window that can read the whole project: the nearest folder above the page with `.git`, `package.json`, `project.godot` or a Vite config, otherwise the page's own folder. Relative CSS, JS, images, `fetch()` of local files and ES modules all load. The page reloads when any file in the project changes (turn off **Live reload** to stop that), and right-click → **Inspect Element** opens Web Inspector.

## Exam Quest games

Exam Quest's Arcade can open a game in Godot instead of the browser. It opens `devboard://play?dir=<folder under ~/Code>&secs=<play time>&name=<title>&sid=<session id>`; DevBoard runs `godot --path` on that project (only folders inside `~/Code` with a `project.godot`). 30 seconds before the play time ends the island shows **Save your game, closes in 30 seconds** (again at 10 seconds), then the game is closed. **End now** on the site sends `devboard://end`, which starts the same 30-second warning straight away.

So the site can refund unused play time, DevBoard serves a status endpoint on loopback only, started at launch:

```
GET http://127.0.0.1:47620/game
{"name": "Cook", "running": true, "sid": "abc"}
```

`sid` and `name` are the current game's, or the last game's once it has closed (`null` before any game). `running` is true until the Godot process exits. Responses send `Access-Control-Allow-Origin: *` and `Access-Control-Allow-Private-Network: true` (OPTIONS preflight answers 204), plus `Cache-Control: no-store`. Any other path returns 404.

## Shortcuts

| Keys | Action |
|---|---|
| ⌥⇧D | Open / close the board |
| ⌥⇧A / ⌥⇧L / ⌥⇧F | Agents / School / Files (focuses search) |
| ⌥⇧M / ⌥⇧C | Monitor / Clips |
| ⌥⇧S | Screenshot (region; press Space to pick a window) |
| ⌥⇧R | Start / stop recording |
| ⌥⇧X | Save the last 30 s (instant replay) |
| ⌥⇧H | Hide / show the island |
| ⌥⇧T | Activity |
| ⌥⇧W | Screen filter: Off → Warm → Cool |

## Memory use

- **Replay buffer:** it is hardware-encoded (H.264) into 5-second files on disk, never into RAM. Saving a replay or finishing a recording joins those files without re-encoding.
- **Capture:** it uses the YUV 4:2:0 pixel format with a 4-frame queue.
- **Agent transcripts:** they are read incrementally, and only the last 80 lines per agent are kept.
- **Process scan:** it only runs while the Monitor tab is open. Otherwise DevBoard checks two kernel counters every 3 s.
- **Thumbnails:** they are small and held in a bounded cache.

## Build

Requires macOS 26 and the Swift 6.2+ command line tools. Xcode is not needed.

```
scripts/build-app.sh          # release build, sign, install to /Applications
open /Applications/DevBoard.app
```

On first launch macOS asks for **Screen Recording** permission. Turn it on for DevBoard in System Settings → Privacy & Security, then relaunch. The build script signs with a local self-signed identity called "DevBoard Local Signing", if one exists in your keychain, so the permission survives rebuilds.

Files are saved to `~/Movies/DevBoard/{Clips,Screenshots}`. With **Store clips compactly** on (the default), saved clips are re-encoded as HEVC in the background, which makes them about 40–70% smaller. They still play in DevBoard; **Download** makes a full-size H.264 copy that plays everywhere.
