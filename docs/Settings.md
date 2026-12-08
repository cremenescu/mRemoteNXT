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
