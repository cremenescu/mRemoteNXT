# Settings

**mRemoteNXT › Settings…** (⌘,) is laid out like the connection editor: the pages on the left, first those that apply to every connection, then a group for each protocol. Settings apply to the app as a whole, except the master password, which belongs to the file in the frontmost window. A change applies at once.

## General

| Setting | Default | What it does |
|---|---|---|
| Interface language | System default | English, Czech, French, Polish, Brazilian Portuguese, Romanian or Turkish. It follows the system language unless you pick one, and switches without a restart. |
| Reopen the same configuration files on launch | on | One window per file, as they were left. |
| Reopen last session's connections on launch | on | |
| Opening a connection that is already open | Open a new tab | Or switch to its tab, which keeps one session per connection: a second RDP logon as the same user takes the Windows session away from the first tab. **Duplicate tab** in the tab menu always opens a new tab. |
| Show what's new after an update | on | The release notes, once per new version. |

## Appearance

| Setting | Default | What it does |
|---|---|---|
| UI font size | 13 | Text size of the tree and the editor. |
| Row height | 22 | Height of a row in the tree. |
| Show protocol type in list | off | Shows RDP, SSH and so on next to each connection. |
| Live preview when the pointer rests on a tab | off | A small live picture of a tab that is not on screen. |
| Menu bar in full screen | As macOS shows it | Or after 3 seconds at the top edge, or never (⌃⌘F leaves full screen). |

## Keyboard

| Setting | Default | What it does |
|---|---|---|
| Command acts as Ctrl (RDP and VNC) | Both Command keys | Or only the left, or only the right one. |
| ⌘W closes the tab | on | Off: ⌘W reaches an RDP session as Ctrl+W. |

## Saving

| Setting | Default | What it does |
|---|---|---|
| Save changes automatically | every 5 min | Writes the file on its own while it has unsaved changes. |
| Backup copies to keep | 10 | Copies in `backups/` next to the file; the oldest beyond this number are deleted. |
| Save the settings to a file | off | Keeps these settings in a file you choose, written like the configuration. See [The settings file](#the-settings-file). |

## Passwords

| Setting | Default | What it does |
|---|---|---|
| Master password | | See [Credentials](Credentials.md#master-password). |
| Show password in clear in status bar | off | Shows the selected connection's password instead of dots. |
| 1Password | | Whether `op` is found, and how to set it up. See [Credentials](Credentials.md#1password). |

## SSH · Telnet: Terminal

| Setting | Default | What it does |
|---|---|---|
| Terminal font size | 13 | ⌘= and ⌘- change it for the session. |
| Terminal theme | Default | Colors of SSH, Telnet and SFTP tabs. |
| Cursor blink | Medium | Off, slow, medium or fast. |
| Terminal scrollback | 10,000 lines | History a terminal keeps; applies to open tabs too. More lines take more memory. |
| Update tab title from terminal | on | Programs that set the window title rename the tab. |
| Use Option as Meta key | off | See [SSH](SSH-Telnet-SFTP.md#the-option-key). |

## RDP

### Display

| Setting | Default | What it does |
|---|---|---|
| Optimize RDP for Retina | on | See [RDP](RDP.md#display). |
| Scaled RDP image | Automatic | Smooth or sharp pixels when the RDP picture is scaled. |

### Keyboard

| Setting | Default | What it does |
|---|---|---|
| Send keystrokes as key positions (RDP) | on | See [RDP](RDP.md#keyboard). |
| Option key sends Alt (RDP) | on | |

### Local resources

| Setting | Default | What it does |
|---|---|---|
| Shared folder (RDP) | none | The folder a connection without its own shares under `\\tsclient`. |

### Disconnect

| Setting | Default | What it does |
|---|---|---|
| Close tab on disconnect (RDP) | off | |
| Reconnect automatically when disconnected from the server (RDP) | off | The tab waits until the server takes connections again, after a restart for example, and reconnects. Each tab can also turn it on or off where it shows the disconnect. |
| Bring a tab that reconnected by itself to the front (RDP) | off | |

### Certificates

| Setting | Default | What it does |
|---|---|---|
| RDP certificates | Ask when not trusted | What happens when this Mac does not trust a server's certificate: ask, refuse, or accept it without checking. A certificate the Mac trusts, or one you trusted before, connects without asking. A connection whose Server Authentication is "Don't connect if authentication fails" is never accepted unseen: under Accept all it asks. |
| Remembered certificates | | The certificates trusted with **Trust and Connect** or **Trust the New Certificate**, one per server and port. **Show…** lists them, each with who it was issued to, until when it is valid, when you trusted it and the start of its SHA-256 fingerprint (all of it on hover). Select some (⌘ and ⇧ as in Finder, ⌘A for all) and press **−** or Delete to forget them; **Forget All** forgets every one. A forgotten certificate asks again at its next connection. |

## VNC: Clipboard

| Setting | Default | What it does |
|---|---|---|
| Share the clipboard with VNC sessions | on | Text only. |

## External tools

The commands that can be run on a connection. See [External tools](External-Tools.md).

## Advanced

| Setting | Default | What it does |
|---|---|---|
| Diagnostic logging (RDP) | off | Writes `~/Library/Logs/mRemoteNXT/mRemoteNXT.log`. |

## The settings file

**File › Export Settings…** writes the settings to an XML file, `confSettings.xml` unless you name it otherwise, and **File › Import Settings…** reads one back, so that after a reinstall, or on another Mac, the app is set up as before without going through every page again.

The file holds every setting on these pages, the external tools with their command lines as they are, and the Quick Connect history, in clear text. The master passwords are not in it (they stay in the Keychain, one per configuration file), and neither are the remembered RDP certificates. It is laid out like a configuration file, one element per page with its settings as attributes:

```xml
<mRemoteNXTSettings ConfVersion="1.0" App="…" Saved="…">
  <General Language="auto" RestoreWindows="true" RestoreSessions="true" ReopenSwitchesToTab="false" ShowWhatsNewAfterUpdate="true" />
  <Appearance UIFontSize="13" RowHeight="22" ShowProtocol="false" TabHoverPreview="false" FullScreenMenuBar="system" />
  <!-- one element for each page of Settings -->
  <ExternalTools>
    <Tool Name="Ping" CommandLine="ping -c 5 %Host%" />
  </ExternalTools>
  <QuickConnect Protocol="SSH2">
    <Entry Protocol="SSH2" Address="admin@server01" />
  </QuickConnect>
</mRemoteNXTSettings>
```

**Save the settings to a file**, under Saving, keeps such a file up to date the way a configuration is saved. Turned on, it asks where (the folder of the configuration in the front window is proposed) and writes the file at once. After that it writes it at the autosave interval when a setting has changed since the last write, and when the app quits; with autosave off, only when the app quits. Each write first copies the file into `backups/` next to it, as many copies as **Backup copies to keep**, and a configuration file in the same folder keeps its own copies apart. The row under the switch shows where the file is and when it was last written. When its folder is not there, a disk that was ejected or a share that is not mounted, the row turns red, and the file is written as soon as the folder is back.

Importing shows what would change before anything does: the settings that differ, page by page, with the value now and the one in the file. Settings missing from the file are left as they are. A setting this version does not have, a value it does not know, or a shared folder that is not on this Mac is listed under **Not applied**, with the reason, and left as it is too. **Keep saving the settings to this file**, on unless you clear it, turns on **Save the settings to a file** with the file you imported. Before the import, the settings in use are written into `backups/` next to that file, so importing that copy undoes the import.

Two Macs can keep the same file, in a synced folder for instance. Each one writes its own settings, the last write is the one in the file, and the version it replaced is in `backups/`.
