# Settings

**mRemoteNXT › Settings…** (⌘,) has three panes: **Appearance**, **External tools** and **Language**. Settings apply to the app as a whole, except the master password, which belongs to the file in the frontmost window.

## Appearance

| Setting | Default | What it does |
|---|---|---|
| UI font size | 13 | Text size of the tree and the editor. |
| Row height | 22 | Height of a row in the tree. |
| Show protocol type in list | off | Shows RDP, SSH and so on next to each connection. |
| Show password in clear in status bar | off | Shows the selected connection's password instead of dots. |
| Terminal font size | 13 | ⌘= and ⌘- change it for the session. |
| Terminal theme | Default | Colors of SSH, Telnet and SFTP tabs. |
| Terminal scrollback | 10,000 lines | History a terminal keeps; applies to open tabs too. More lines take more memory. |
| Cursor blink | Medium | Off, slow, medium or fast. |
| Use Option as Meta key | off | See [SSH](SSH-Telnet-SFTP.md#the-option-key). |
| Update tab title from terminal | on | Programs that set the window title rename the tab. |
| Live preview when the pointer rests on a tab | off | A small live picture of a tab that is not on screen. |
| ⌘W closes the tab | on | Off: ⌘W reaches an RDP session as Ctrl+W. |
| Menu bar in full screen | As macOS shows it | Or after 3 seconds at the top edge, or never (⌃⌘F leaves full screen). |
| Optimize RDP for Retina | on | See [RDP](RDP.md#display). |
| Scaled RDP image | Automatic | Smooth or sharp pixels when the RDP picture is scaled. |
| Send keystrokes as key positions (RDP) | on | See [RDP](RDP.md#keyboard). |
| Option key sends Alt (RDP) | on | |
| Command acts as Ctrl (RDP and VNC) | Both Command keys | Or only the left, or only the right one. |
| Share the clipboard with VNC sessions | on | Text only. |
| Shared folder (RDP) | none | The folder a connection without its own shares under `\\tsclient`. |
| Close tab on disconnect (RDP) | off | |
| Reopen last session's connections on launch | on | |
| Reopen the same configuration files on launch | on | One window per file, as they were left. |
| Save changes automatically | every 5 min | Writes the file on its own while it has unsaved changes. |
| Backup copies to keep | 10 | Copies in `backups/` next to the file; the oldest beyond this number are deleted. |
| Show what's new after an update | on | The release notes, once per new version. |
| Diagnostic logging (RDP) | off | Writes `~/Library/Logs/mRemoteNXT/mRemoteNXT.log`. |
| Master password | | See [Credentials](Credentials.md#master-password). |
| 1Password | | Whether `op` is found, and how to set it up. See [Credentials](Credentials.md#1password). |

## External tools

The commands that can be run on a connection. See [External tools](External-Tools.md).

## Language

The interface is in English, Czech, French, Polish, Brazilian Portuguese, Romanian and Turkish. It follows the system language unless you pick one, and switches without a restart.
