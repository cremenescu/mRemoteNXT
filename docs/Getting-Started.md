# Getting started

![The main window: the connection tree on the left, an SSH session in a tab](../examples/screenshots/screenshot-hero.png)

## A configuration file

mRemoteNXT works on mRemoteNG's configuration file, `confCons.xml`. On first launch the window is empty:

- **File › New configuration…** (⇧⌘N) creates a new, empty file wherever you choose.
- **File › Open confCons.xml…** (⌘O) opens an existing one: your own, or one copied from mRemoteNG on Windows.

The next launch reopens the same file. **File › Close configuration** empties the window.

Each file opens in a window of its own; **File › New window** (⌘N) opens another. With **Reopen the same configuration files on launch** on in [Settings](Settings.md), the app comes back with one window per file, the way you left them.

To try the app without your own data, open [`examples/demo-config.xml`](../examples/demo-config.xml): it uses IANA documentation addresses, not real hosts.

## The connection tree

The sidebar shows the file's folders and connections, with mRemoteNG's own icons.

- **Search** at the top filters by name, host, protocol or description.
- **Drag** connections and folders to reorder them; drop one on a folder to move it inside. The context menu also has **Move to** and **Copy to**, and **New folder with selection** for several selected items.
- **Right-click** a connection for Connect, Edit, Duplicate, Delete, Copy password, External tools and, for SSH, **Transfer files (SFTP)**.
- The toolbar has New connection, New folder, Expand all, Collapse all, Sort alphabetically and Edit.

Below the tree, a status bar shows the selected connection's host, user, domain and password; click a value to copy it. The password shows as dots unless **Show password in clear in status bar** is on.

## Opening connections

Double-click a connection, or right-click it and choose **Connect**. Each connection opens in a tab, and switching tabs leaves the sessions running.

The light on a tab's icon says how its session stands: green while it is connected, yellow while it connects, red once it has ended or could not connect. RDP is yellow too while it reconnects by itself. Rest the pointer on the icon to read the same in words. An external tool is green while it runs, and a web page has no light.

A connection that already has a tab offers more in its menu: **Switch to its tab** while the session is on, **Reconnect in its tab** once it has ended, and **Connect in new tab**. What a double-click does then is chosen in [Settings](Settings.md#general); unless you change it, it reconnects a tab whose session has ended, and otherwise opens a new one.

- Right-click a tab for Reconnect, Disconnect, Duplicate tab, Rename tab, Connection Info, Full screen and, for RDP and VNC, **Send Ctrl+Alt+Del**.
- With **Live preview when the pointer rests on a tab** on in [Settings](Settings.md), resting the pointer on a tab that is not on screen shows a small live picture of it.
- **Connection Info…** shows what the session negotiated: for RDP the graphics mode, keyboard layout, round trip, bandwidth and frames per second.

## Panels

In mRemoteNG, a connection's **Panel** attribute puts its tab in a group. mRemoteNXT shows each panel as a tab bar of its own at the top of the window. Set **Panel** in the connection editor to move a connection to another group.

## Full screen

A tab can go full screen on its own: **Full screen** in the tab's menu gives that session a Space of its own, and the tab it came from shows **Bring it back**. ⌃⌘F inside the Space brings it back too.

With the whole window in full screen, the sidebar, toolbar and tab bars make way for the session; ⇧⌘] and ⇧⌘[ move between tabs and ⌥⌘T brings the tab bars back.

## Saving and backups

⌘S saves. **Save changes automatically**, every 5 minutes by default, writes the file on its own while it has unsaved changes; it is in [Settings](Settings.md). With it off, quitting or closing a window with unsaved changes asks first.

Before a save overwrites the file, the previous version is copied to `backups/confCons-<timestamp>.xml` next to it. The app keeps the 10 newest copies by default, like mRemoteNG; the number is in Settings.

The file is written the way the same version of mRemoteNG writes it, so it stays usable on Windows.

## Reopening sessions

With **Reopen last session's connections on launch** on, as it is by default, the connections that were open when you quit open again at the next launch.
