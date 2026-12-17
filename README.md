# Scattered Notes

A native app for Mac, Windows and Ubuntu, with companion apps for iPhone, iPad and Android, that organises your scattered notes in two steps:

1. **Capture**: jot a thought in seconds from anywhere with a global shortcut (`⌥ + N` on a Mac, `Ctrl + Alt + N` on Windows), no matter what you're doing.
2. **Unify**: the **Dashboard** builds itself from what you wrote. Every to-do and every line that mentions a day ("call the bank tomorrow", "team dinner on friday") is collected from all your notes into one view. There is nothing to set up or maintain.

Notes are stored as plain Markdown files on disk, organised under **Projects** and **Areas**. All the apps use the same files, so one synced folder works on a Mac, a PC, a Linux machine and a phone.

![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-blue)
![Swift 6](https://img.shields.io/badge/Swift-6.0-orange)
![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-green)
![Windows 11](https://img.shields.io/badge/Windows-11-blue)

<p align="center">
  <img src="docs/quick-capture.png" alt="Scattered Notes Quick Capture HUD" width="680" />
</p>

<p align="center">
  <img src="docs/dashboard.png" alt="Scattered Notes Dashboard showing overdue, today and upcoming items" width="820" />
</p>

---

## How to install

Go to the [latest release](https://github.com/and/scattered-notes/releases/latest) and download the file for your computer.

### Mac

**Requirements:** macOS 14 (Sonoma) or later. Works on Apple silicon and Intel Macs.

1. Download `ScatteredNotes-<version>-mac.zip`.
2. Double-click the zip to unzip it.
3. Drag **ScatteredNotes.app** into your **Applications** folder.
4. Open it. The app is signed and notarized by Apple, so it opens without a warning.

**First launch**
- The Dashboard opens first. Press `⌥ + N` in any app to capture your first note.
- If the Mac is signed in to iCloud, the app keeps your notes in its own iCloud Drive folder, **iCloud Drive → Scattered Notes**. That folder is shared with the iPhone and iPad app and your other Macs. If you already have notes, the app asks once before moving them.
- Without iCloud, notes are saved in `~/Documents/ScatteredNotes/`. To switch at any time, choose **Scattered Notes → Settings → Notes Folder** and click **Use iCloud Drive**, **Change…** (any folder) or **Use Default**. Existing notes move with it.
- The two global shortcuts, `⌥ + N` (Quick Capture) and `⌥ + F` (search), can be changed in **Settings → Global Shortcuts**. If a shortcut doesn't respond, another app may already use it; pick a different one.
- The app also lives in the menu bar, so Quick Capture and your recent notes are one click away.

**Updating:** from version 1.1.1 the app checks GitHub once a day and, when a new version is out, shows what changed and asks before installing. Click **Install and Relaunch** to update in place, or choose **Scattered Notes → Check for Updates…** at any time. Turn automatic checks off in **Settings → Updates**. Your notes are plain files in the notes folder and are not touched.

**Uninstalling:** quit the app and drag it to the Trash. Your notes stay in the notes folder. To also remove the app's settings, run `defaults delete com.scatterednotes.app` in Terminal.

### Windows (preview)

**Requirements:** Windows 11. The download runs on Intel, AMD and Arm PCs; nothing else needs to be installed.

1. Download `ScatteredNotes-<version>-windows.exe`.
2. Move it somewhere permanent, for example a `Scattered Notes` folder in your user folder.
3. Double-click it. The app is not signed yet, so Windows SmartScreen may say it "protected your PC". Click **More info → Run anyway**.

**First launch**
- The Dashboard opens first. Press `Ctrl + Alt + N` in any app to capture a note, and `Ctrl + Alt + F` to search all notes. Both can be changed in **Settings**.
- Notes are saved in `Documents\ScatteredNotes`. To use the same notes as on a Mac, choose **Settings → Notes folder → Choose Folder…** and pick the folder the Mac uses. For iCloud Drive, install iCloud for Windows and pick `iCloud Drive\Scattered Notes`. The app then asks whether to move the notes you have into that folder or to use the folder as it is; choose **Use Without Moving** when it already holds your notes.
- Closing the window keeps the app running in the notification area (the system tray), so the shortcuts keep working. Use **Quit Scattered Notes** in its menu to stop it. **Settings → Startup** starts it when you sign in.

**Updating:** from version 1.1.1 the app checks GitHub once a day and, when a new version is out, shows what changed and asks before installing. **Install and Restart** replaces the exe in place. Before it does, the app checks the download against the size and checksum GitHub holds for it and makes sure the new version starts on your PC; if not, the version you have is kept. You can also choose **Check for Updates…** in the tray menu, and turn automatic checks off in **Settings → Updates**.

**Uninstalling:** quit the app and delete the exe. Your notes stay in the notes folder. Settings are in `%APPDATA%\ScatteredNotes`.

**Building from source:** see [DEVELOPMENT.md](DEVELOPMENT.md).

### Ubuntu (preview)

**Requirements:** Ubuntu 24.04 or later with the standard GNOME desktop, on Intel, AMD or Arm. Nothing else needs to be installed.

Download it from the [Linux preview release](https://github.com/and/scattered-notes/releases/tag/v1.3.8-linux). Pick `amd64` / `x64` for Intel and AMD PCs, `arm64` for Arm.

- **The .deb (recommended):** download `scattered-notes_<version>_amd64.deb` and open it, or run `sudo apt install ./scattered-notes_*_amd64.deb`. It installs for every user of the computer, in `/opt/scattered-notes`, and asks for your password. Remove it with `sudo apt remove scattered-notes`.
- **Without admin rights:** download `ScatteredNotes-<version>-linux-x64.tar.gz`, then run `tar -xzf ScatteredNotes-*-linux-*.tar.gz` and `ScatteredNotes-*-linux-*/install.sh`. It installs for you only, in `~/.local/share/scattered-notes`. The unpacked folder can be deleted afterwards.

Either way, **Scattered Notes** appears in the app grid. Use one or the other: if you switch to the .deb, first run `install.sh --uninstall`, because a copy installed for you takes the place of the .deb's in the app grid.

To build it from source instead, install the .NET 10 SDK (`curl -sSL https://dot.net/v1/dotnet-install.sh | bash -s -- --channel 10.0`), clone the repo and run `PATH=$HOME/.dotnet:$PATH scripts/install-linux.sh`.

**First launch**
- The Dashboard opens first. Press `Ctrl + Alt + N` anywhere to capture a note, and `Ctrl + Alt + F` to search all notes. Ubuntu doesn't let apps take over keys, so the app adds both as GNOME custom shortcuts, listed in **Settings → Keyboard → View and Customize Shortcuts → Custom Shortcuts**. They also start the app if it isn't running. Change them in the app's **Settings**. On desktops other than GNOME, bind any key to `~/.local/share/scattered-notes/ScatteredNotes --quick-capture` (or `--search`).
- Notes are saved in `~/Documents/ScatteredNotes`. To share notes with a Mac or PC, choose **Settings → Notes folder → Choose Folder…** and pick a folder a sync app (for example Syncthing, Dropbox or Nextcloud) keeps in step. The app then asks whether to move the notes you have into that folder or to use the folder as it is.
- Closing the window keeps the app running in the top bar, so the shortcuts open it straight away. Use **Quit Scattered Notes** in its menu to stop it. **Settings → Startup** starts it when you sign in.

**Updating:** install the new version's .deb, or run the new version's `install.sh`. With a clone, run `scripts/install-linux.sh` again after `git pull`. The app doesn't update itself on Linux yet.

**Uninstalling:** `sudo apt remove scattered-notes` for the .deb. For the other install, `install.sh --uninstall` (or `scripts/install-linux.sh --uninstall`) removes the app, its launcher and its shortcuts. The GNOME shortcuts stay listed in **Settings → Keyboard** after `apt remove`; delete them there. Your notes stay in the notes folder. Settings are in `~/.config/ScatteredNotes`.

### iPhone and iPad (preview)

**Requirements:** iOS 17 or later. Coming soon to TestFlight, Apple's beta app, which installs updates automatically. Until then, build it from source with Xcode (see [DEVELOPMENT.md](DEVELOPMENT.md#iphone-and-ipad-app)).

- Four parts: the **Dashboard** (tick to-dos, tap an item to open its note), **Notes** (search, edit, swipe to delete), **Quick Capture** (the pencil on the Dashboard) and **Settings**.
- If the iPhone is signed in to iCloud, notes are kept in **iCloud Drive → Scattered Notes**, the same folder the Mac app uses, and changes from your Mac show up as they sync.
- Otherwise, or after **Settings → Use Folder on This iPhone**, notes are saved on the device and show up in the Files app under **Scattered Notes**. **Settings → Choose Folder…** picks any other folder in Files. Picked folders reload when you switch back to the app, and you can pull down to refresh.
- **Share from another app:** tap **Share → Scattered Notes** in Photos, Safari, Messages or any app that shares photos, text or a link. You can add or edit the text and pick the Inbox or a project. The note is filed the next time you open Scattered Notes, and words such as "tomorrow" count from the day you shared.
- **Morning summary:** turn on **Settings → Notifications → Morning Summary** and pick a time (8:00 to begin with). Each morning one notification lists what is planned that day and how many to-dos are overdue; tap it to open the Dashboard. Nothing is sent on a day with nothing planned. The summary is prepared when you leave the app and refreshed in the background when iOS allows, so a tick made on the Mac just before may not be counted yet.

### Android (preview)

**Requirements:** Android 8 or later.

- **From GitHub:** download `ScatteredNotes-<version>-android.apk` from the [latest release](https://github.com/and/scattered-notes/releases/latest) on your phone and open it. Android asks once to allow installing apps from your browser. The app checks GitHub once a day for a new version and asks before installing it; **Settings → Check for Updates** checks at once.
- **From Google Play:** coming soon. Play updates the app itself. The Play and GitHub versions are the same app, so either can update the other.

- The same four parts as on iPhone. Text shared from another app (**Share → Scattered Notes**) opens Quick Capture.
- Notes are saved inside the app. To share them with a computer, choose **Settings → Choose Folder…** and pick a folder a sync app (for example Syncthing, Dropbox or OneDrive) keeps in step with your computer's notes folder. Notes written before you chose a folder stay on the phone; Settings then offers to copy them into the chosen folder.
- The app reloads when you switch back to it, and you can pull down to refresh. A note changed on another device is never saved over unseen: if that happens while you are typing in it, the newer version stays in the note and what you typed is kept beside it as "<title> (conflicting copy)".
- **Morning summary:** turn on **Settings → Morning summary**, allow notifications, and pick a time. The summary is worked out from the notes at that moment. On Android 14 and later, tap **Allow Exact Time** once, or Android may send it up to an hour late.

---

## Features

- 🖼️ **Pictures and scans in notes**: keep a prescription, a receipt or a whiteboard photo with the note about it.
  - Mac: drag a picture or PDF onto the text, paste one with ⌘V, or choose **Add Picture…** from the note's **…** menu. iPhone: tap the picture button in a note and choose **Scan Document** (the camera finds, crops and straightens each page) or **Choose Photos**.
  - On the Mac each picture shows in the text, under its link (in small grey type); click it to open it, right-click it to show it in Finder or take it out of the note. On the iPhone the pictures show in a row under the text; tap to see one full screen, hold to take it out. The note list shows a 🖼 in place of a picture's link.
  - Each is a file in the `attachments` folder of the notes folder, linked from the note as `![](attachments/2026-12-03-101500-a1b2.jpg)`, so Obsidian and other Markdown apps show it too. Photos are made smaller (2400 pixels on the longest side) before they are saved, so a page takes a few hundred kilobytes of iCloud. Taking a picture out of a note leaves its file in place.
  - Windows and Linux: the preview (the split and preview modes of a note) shows each picture, and a click opens it; the note list shows a 🖼 in place of the link. Pictures cannot be added there yet: paste and drag are not supported, and PDF, HEIC and TIFF files show by name. Android shows the links as text for now.

- 🪟 **Float a note (Mac)**: choose **Float Note** from the **…** menu in a note's header, or right-click a note and choose **Float Note**. The note opens in a small window with only its title and text, and it stays above other windows (a browser, for example) and on every desktop. Drag it to the edge of the screen and resize it as small as you like. Click the button in its header, or the red close button, to put it away; the note stays in the app.

- ⚡️ **Global Quick Capture (⌥ + N)**:
  - Floating Spotlight/Raycast-style HUD modal accessible from anywhere across macOS.
  - Auto-focused multiline editor.
  - Instant project/destination selector (capture directly to `Inbox` or pick an active `Project`/`Area`).
  - Inline `#tag` extraction.
  - Press `⌘ + Enter` to save & auto-dismiss.
  - Press `Esc` to cancel.
- 🗓️ **Dashboard**: your notes' to-dos and plans on one page (see [Dashboard](#dashboard)).
  - Overdue, Today, Next 14 Days and open to-dos, collected from every note.
  - Counters for overdue, today, upcoming and open to-dos.
  - Tick any item off from the dashboard or from the note's agenda column.
- 🪵 **Log notes**: start a note's title or first line with `Log -` and it becomes a log book.
  - Pressing Return starts a new line with the time already written, in the form log files use: `2026-11-05T09:52:40+05:30 took a break, tea and a walk`
  - Use it for anything you want a record of in order: a reading or work day, a workout, symptoms, a build, a trip.
  - Monospaced font, with the times in a quieter grey so the entries read first.
  - Plain text, so `tail`, `lnav`, `grep` and other log readers can read the note as it is. See [docs/log-notes.md](docs/log-notes.md).
  <p align="center"><img src="docs/log-notes.svg" alt="A log note of a reading day: started reading, a break, resumed, lunch. Each line starts with its time" width="720" /></p>
- 🔗 **Links between notes**: the Links column beside a note.
  - Lists the notes it mentions by title or with `[[Title]]`, and the notes that mention it. "Make this a link" turns a plain mention into `[[Title]]`.
  - Related notes share a `#tag` or `@person`, or many uncommon words. Suggested notes have a similar meaning (off by default; it uses Apple's on-device word model).
  <p align="center"><img src="docs/note-links.svg" alt="A note mentions the word budget; the Links column lists the linked, related and suggested notes" width="720" /></p>
- 🔎 **Global Search (⌘ + K or ⌥ + F)**: Spotlight-style palette over all notes with ranked results and highlighted snippets. `⌥ + F` works from any app.
- 📂 **Full 3-Pane View**:
  - **Sidebar**: Quick access to *Inbox*, *All Notes*, *Projects*, and *Areas* with live badge counts and inline creation.
  - **Notes List**: Full-text instant search across titles, contents, and `#tags`. Sort by modified date, creation date, or title.
  - **Markdown Editor**: Syntax highlighting, split view, and live preview.
  - **Interactive Checklists**: Click `- [ ]` checkboxes in live preview or split view to check them off directly.
- 💾 **Local & Open Storage**:
  - Notes are saved as plain `.md` files under `~/Documents/ScatteredNotes/`:
    - `Inbox/`
    - `Projects/<ProjectName>/`
    - `Areas/<AreaName>/`
  - YAML frontmatter maintains metadata (`id`, `title`, `type`, `target`, `tags`, `pinned`).
  - Live directory file watching automatically synchronizes external modifications (e.g. from Obsidian, Finder, or Git).
- 🏷️ **Menu Bar Companion**:
  - Native menu bar status item for instant capture, opening the main window, and accessing recent notes.

---

## Dashboard

The Dashboard is the app's home view: today's date, four live counters (**overdue**, **today**, **upcoming**, **open to-dos**) and a plain list of everything you've written that needs doing, gathered from all your notes in one place. Each item shows which note it came from; click the note name to jump straight to it. Nothing to set up: write a to-do or a day in any note and it shows up here.

It reads every note and lists the lines that need action:

- **Checklist items**: `- [ ] Renew passport`
- **Plain lines that read as plans**, no checkbox needed: lines starting with an action verb (`fix the login bug`, `call the bank`), an intent (`need to renew passport`, `I'll email Sam`, `don't forget the charger`) or `todo`. Questions and lines ending in `:` don't count. Ticking one turns it into `- [x] …`.
- **Dated or relative lines**: any line that mentions a day, even without a checkbox.

| Writes like | Means |
| :--- | :--- |
| `@2026-10-30`, `2026-10-30` | that date |
| `today`, `tonight`, `tomorrow` | day written, or the next day |
| `day after tomorrow`, `in 3 days`, `in 2 weeks` | counted from the day written |
| `the day after` | one day after the closest dated line above it |
| `friday`, `next friday` | next such weekday |
| `next week` | 7 days after the day written |
| `oct 30`, `30 October`, `Oct 30th` | that date (next year if it already passed by more than six months) |
| `22nd of the next month`, `22 of this month` | that day of next or this month (not set if the month has no such day) |
| `on the 22nd` | the next 22nd, today included |
| `end of the month`, `end of next month` | the last day of that month |

**Relative words use the day you wrote the line**, not the day the note was created or last opened. When a note is saved, the app writes the day into the line, like `call the bank tomorrow 📅 2026-10-27`, and `✅ 2026-10-28` when you tick it (the format the Obsidian Tasks plugin uses). So the date is in the file, any other app can read it, and editing or rewording a line later never moves it. Edit the date in the marker if you want a different day; the marker wins over the words. A line written in another app has no marker until the note is next saved in Scattered Notes; until then it is dated from when the note was last updated.

**To-dos that repeat.** Write the repeat in plain words on a to-do: `- [ ] log daily food`, `water plants every 3 days`, `gym every monday and thursday`, `pay rent every month`. When the note is saved the app writes the rule and the first day into the line: `- [ ] log daily food 🔁 every day 📅 2026-11-20`. The Dashboard then shows one item for each day since the first day, so after two missed days you see both days overdue and today. Each day is ticked on its own: ticking writes a ticked copy of the line under it (`- [x] log daily food 🔁 every day 📅 2026-11-20 ✅ 2026-11-22`), the shape the Obsidian Tasks plugin writes, and unticking removes the copy. Only the last 7 missed days are listed; older ones show as "N earlier days", and moving the first day of the to-do forward drops them. Ticking the checkbox in the note itself ticks today. The words of the line decide whether it repeats: deleting the `🔁` marker from `water plants every week` brings it back on the next save. To stop a to-do repeating, take the repeat words out of the line, or start it with an ending verb such as `cancel` or `stop` (`cancel monthly subscription` is done once). On Windows and Linux the day of a repeating to-do is changed by editing its 📅 day in the note.

**Completed items** are listed in a folded **Completed** section at the bottom of every dashboard, newest tick first, each under the day it was ticked (from its `✅` marker). Ticked items from before the markers existed are listed under **Earlier**. Click the heading to open it; unticking an item there puts it back among the open ones.

**Move a note by dragging it** from the list onto a project, or onto the Inbox, in the sidebar. `⌘ + Z` moves it back.

**Pin a project** to keep it at the top of the project list, also where you pick a project for a note. Mac: right-click it in the sidebar and choose **Pin Project**. iPhone: swipe it to the right, or hold it, in **Folders**. The pin is kept in the project's folder, so your other Macs and iPhones show it too.

**Project dashboards**: selecting a project or area in the sidebar opens a dashboard with only that project's to-dos and dates. Open a note from the list to edit it; **<Project> Dashboard** at the top of the list brings the dashboard back.

**Completing items**: click the circle next to an item on the dashboard or in the note's agenda column (right margin of the editor, toggled with the sidebar button). Completing a plain dated line turns it into a checked item (`- [x] ...`) in the note.

---

## AI apps (Mac)

AI apps on your Mac can search, read and add to your notes through a small server built into Scattered Notes (the Model Context Protocol, MCP). It is off until you turn it on.

1. Open **Settings → AI Apps → Access and Activity…** and turn on reading, and adding if you want it.
2. Connect the app:
   - **Claude Desktop**: click **Copy Setup for Claude Desktop**. In Claude, open **Settings → Developer → Edit Config**, paste inside `"mcpServers"`, and restart Claude.
   - **ChatGPT**: click **Copy Setup for ChatGPT**, paste at the end of `~/.codex/config.toml`, and restart ChatGPT.

| Can | Can't |
| :--- | :--- |
| Search, list and read notes, projects and to-dos | Delete a note |
| Create a note and add text at the end of one, if you allow it | Change text already in a note |

**Activity** lists each time an app connected or asked for something: when, which app, which model, what it searched for and which notes it got. It is kept in `~/Library/Application Support/ScatteredNotes/ai-activity.jsonl`, on this Mac only, and is never cleared by the app. A request that can't be logged is refused. macOS tells Scattered Notes which app started the server. The model is known only when the app or the model states it, so it can be missing or wrong.

The server runs only while an AI app uses it and does not listen on the network. Apps that connect only to servers on the internet can't use it.

---

## Privacy

Scattered Notes collects no data. See [PRIVACY.md](PRIVACY.md).

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌥ + N` | Trigger Floating Quick Capture HUD (any app) |
| `⌥ + F` | Search all notes (any app) |
| `⌘ + K` | Search all notes (inside the app) |
| `⌘ + O` | Go to a project, person or tag: type part of its name (`#` for tags, `@` for people), `↵` goes there and leaves the keyboard in its notes |
| `←` / `→` | In the notes list, `←` goes to the project list (on the open note's project) and `→` comes back; `↑` from the first note reaches the dashboard row, then the search box |
| `⌘ + ↵` | Save note in Quick Capture |
| `Esc` | Dismiss Quick Capture; in the main window go back to the Dashboard, then hide the window |
| `↵` | On a selected note, start editing it (cursor after the searched word when opened from a search) |
| `⌘ + N` | New Note in current project/inbox (Main Window) |
| `⇧ + ⌘ + D` | Insert today's date (`2026-12-10`) where the cursor is; also in the **Insert** menu and on a right-click in the text |
| `⌥ + ⇧ + ⌘ + D` | Insert the date and time (`2026-12-10 14:05`) |
| `⌘ + +` / `⌘ + −` / `⌘ + 0` | Make the text of notes bigger, smaller, or the usual size; also in the **View** menu and in **Settings → Text** |
| `Space` | On the Dashboard, tick or untick the item the arrow keys are on |
| `⌘ + Q` | Quit application |

Both global shortcuts can be changed in **Settings → Global Shortcuts**.

### Keyboard navigation on Windows and Ubuntu

Use `Ctrl` where the table above says `⌘`.

| Shortcut | Action |
| :--- | :--- |
| `Ctrl + O` | Go to a project, person or tag (`#` for tags only, `@` for people only); `↵` goes there and leaves the keyboard in its notes |
| `↑` / `↓` | In the sidebar, move through Dashboard, All Notes, Inbox, projects, people and tags as one list; in the notes list, between notes; on the Dashboard, between items |
| `→` | Sidebar: go on to the notes list (or the first Dashboard item). Notes list: open the note in the editor |
| `←` | Notes list or Dashboard: back to the sidebar (from All Notes, onto the open note's project) |
| `←` | In the note's text, with the cursor before the first character: back to the notes list, the note still selected (`Esc` goes back to the Dashboard) |
| `Ctrl + Shift + D` | Insert today's date (`2026-12-10`) where the cursor is; also on a right-click in the text |
| `Ctrl + Alt + Shift + D` | Insert the date and time (`2026-12-10 14:05`) |
| `Space` | On a Dashboard item, tick it or untick it |
| `↵` | On a Dashboard item, open its note |
| `Ctrl + Q` | Quit |
