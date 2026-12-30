# Coming from mRemoteNG

mRemoteNXT reads and writes the same `confCons.xml`, so one file can be used on Windows and on the Mac. The code is written for the Mac from scratch, not ported from mRemoteNG.

## The same

- The folder tree, icons, inheritance and panels.
- The master password, its default, and files encrypted as a whole.
- Schemas 2.6 to 2.9, written back as the same mRemoteNG version writes them, with a backup of the previous version on every save (10 copies, as mRemoteNG keeps).
- External tools with the same macros, and external application connections.
- [Quick Connect](Connections.md#quick-connect) in the toolbar.
- Credentials from 1Password, with mRemoteNG's attributes, for connections, folders and the Remote Desktop Gateway.
- The Remote Desktop Gateway settings of each connection.

## Different on the Mac

- **SSH and Telnet** run the system's `ssh` and `telnet` in the tab, instead of PuTTY. Your `~/.ssh/config`, keys and agent apply.
- **SFTP** opens `sftp` in a tab, from the context menu of an SSH connection.
- **Jump hosts**: an SSH connection can go through another one in the tree.
- **External tools** do not come with the connection file: mRemoteNG keeps them on the PC, in `extApps.xml`. An external application connection only names its tool, so [add one with the same name](External-Tools.md#external-applications).
- **Keys**: ⌘ acts as Ctrl in RDP and VNC, and Ctrl+Option+Delete sends Ctrl+Alt+Del.
- **Files from Windows** paste into the Finder through a file provider, after you allow it once.
- **Full screen** can give one session a Space of its own.
- **Royal TS** documents and `.rdp` files can be imported, and `rdp://` links open.

## Not there yet

- RDP: printers, smart cards, ports and the microphone are not redirected; `RedirectClipboard` is not read, so the clipboard is always shared; drive redirection is one shared folder, not whole drives.
- VNC: proxies are not supported; the clipboard carries text only.
- External applications open graphical programs in their own window, not inside the tab.
- `Panel` inheritance across several folder levels is partial.
- Quick Connect (`ssh://user@host:port`) from the command line.
- Schemas newer than 2.9 are untested.

## Keep in mind

mRemoteNG 1.76 (schema 2.6) does not know the 1Password attributes and drops them when it saves the file. mRemoteNG 1.78 opens a fixed RDP resolution as Smart size and drops it when it saves.
