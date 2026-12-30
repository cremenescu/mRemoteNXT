# Settings

**mRemoteNXT › Settings…** (⌘,) is laid out like the connection editor: the pages on the left, first those that apply to every connection, then a group for each protocol. Settings apply to the app as a whole, except the master password, which belongs to the file in the frontmost window. A change applies at once.

## General

| Setting | Default | What it does |
|---|---|---|
| Interface language | System default | English, Czech, French, Polish, Brazilian Portuguese, Romanian or Turkish. It follows the system language unless you pick one, and switches without a restart. |
| Reopen the same configuration files on launch | on | One window per file, as they were left. |
| Reopen last session's connections on launch | on | |
| Double-click on a connection that already has a tab | Reconnect an ended tab, else open a new one | Or always open a new tab, or switch to its tab, reconnected if its session has ended. Switching keeps one session per connection: a second RDP logon as the same user takes the Windows session away from the first tab. The connection's menu in the tree offers every choice, whatever is set here, and **Duplicate tab** in the tab menu always opens a new tab. |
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
| Left Command key, Right Command key (RDP and VNC) | Ctrl | Mac: the key keeps the Mac's shortcuts. Ctrl: ⌘C and the like reach the session as Ctrl+C. Windows key (RDP): every chord with the key reaches Windows as Win plus that key, except ⌃⌘F, which still leaves full screen; over VNC it acts as Mac. |
| Left Command on its own opens Start | off | Shown while the left Command key is the Windows key. |
| Windows key only in full screen | off | Shown while a Command key is the Windows key. On: it acts as Mac unless the session is in its own full screen. |
| ⌘W closes the tab | on | Off: ⌘W reaches a connected session, as Ctrl+W from a Command key set to Ctrl. |
| ⌘Q quits the app | on | Shown while a Command key is Ctrl. Off: ⌘Q reaches a connected RDP session as Alt+F4. |

## Saving

| Setting | Default | What it does |
|---|---|---|
| Save changes automatically | every 5 min | Writes the file on its own while it has unsaved changes. |
| Backup copies to keep | 10 | Copies in `backups/` next to the file; the oldest beyond this number are deleted. |
| Save the settings to a folder | off | Keeps these settings in `confSettings.xml` in a folder you choose, written like the configuration. See [The settings file](#the-settings-file). |
| Connection files | none | The folder the configuration in the front window is saved in; choosing one moves the file there. See [The connection files folder](#the-connection-files-folder). |

## Passwords

| Setting | Default | What it does |
|---|---|---|
| Master password | | See [Credentials](Credentials.md#master-password). |
| Show password in clear in status bar | off | Shows the selected connection's password instead of dots. |
| 1Password | | Whether `op` is found, and how to set it up. See [Credentials](Credentials.md#1password). |

## SSH · Telnet

### Terminal

| Setting | Default | What it does |
|---|---|---|
| Terminal font size | 13 | ⌘= and ⌘- change it for the session. |
| Terminal theme | Default | Colors of SSH, Telnet and SFTP tabs. |
| Cursor blink | Medium | Off, slow, medium or fast. |
| Terminal scrollback | 10,000 lines | History a terminal keeps; applies to open tabs too. More lines take more memory. |
| Update tab title from terminal | on | Programs that set the window title rename the tab. |
| Use Option as Meta key | off | See [SSH](SSH-Telnet-SFTP.md#the-option-key). |

### Disconnect

| Setting | Default | What it does |
|---|---|---|
| Close tab on exit (SSH, Telnet) | Never | Always, never, or only on a clean exit. SFTP tabs go by it too. See [SSH](SSH-Telnet-SFTP.md#when-a-session-ends). |
| End the session when the server stops answering (SSH) | off | Applies to SFTP too, and to sessions opened afterwards. See [SSH](SSH-Telnet-SFTP.md#when-the-server-goes-away). |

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
| RDP certificates | Ask when not trusted | What happens when this Mac does not trust a server's certificate, or the server has none because it does not use TLS: ask, refuse, or accept it without checking. A certificate the Mac trusts, or one you trusted before, connects without asking. A connection whose Server Authentication is "Don't connect if authentication fails" is never accepted unseen: under Accept all it asks. |
| Remembered certificates | | The certificates trusted with **Trust and Connect** or **Trust the New Certificate**, one per server and port. **Show…** lists them, each with who it was issued to, until when it is valid, when you trusted it and the start of its SHA-256 fingerprint (all of it on hover). Select some (⌘ and ⇧ as in Finder, ⌘A for all) and press **−** or Delete to forget them; **Forget All** forgets every one. A forgotten certificate asks again at its next connection. |
| Remembered servers | | The servers without TLS that may have the password, accepted with **Trust and Connect** or **Connect Anyway**, and those whose certificate this Mac trusts by itself, one per address and port. **Show…** lists them, each with which of the two it is and since when. They are forgotten as the certificates are, and a forgotten server is asked about again at its next connection. See [RDP](RDP.md#a-server-without-tls). |

### Advanced

| Setting | Default | What it does |
|---|---|---|
| Allow the newer graphics modes, 10 to 10.7 (RDP) | off | Off, the server draws in graphics mode 8 or 8.1. Applies to sessions opened afterwards. See [RDP](RDP.md#display). |
| Diagnostic logging (RDP) | off | Writes `~/Library/Logs/mRemoteNXT/mRemoteNXT.log`. See [RDP](RDP.md#logging). |
| Hide server names and addresses in the log (RDP) | on | The log has `<server 1>` or `<private IPv4 1>` in their place. Can be changed only while the logging is on, and keeps its value when it is off. |
| Hide file and folder names in the log (RDP) | on | The same for copied files, shared folders, sound outputs and the path of your home folder. |

## VNC

### Clipboard

| Setting | Default | What it does |
|---|---|---|
| Share the clipboard with VNC sessions | on | Text only. |

### Disconnect

| Setting | Default | What it does |
|---|---|---|
| Close tab on disconnect (VNC) | off | |

### Advanced

| Setting | Default | What it does |
|---|---|---|
| Remembered servers | | The servers without a certificate that may have the user name and password, accepted with **Trust and Connect** or **Connect Anyway**, and those that have shown a certificate this Mac trusts, one per address and port. **Show…** lists them, each with which of the two it is and since when. They are forgotten as the RDP certificates are, and a forgotten server is asked about again at its next connection. See [VNC](VNC.md#a-server-without-a-certificate). |
| Diagnostic logging (VNC) | off | Writes `~/Library/Logs/mRemoteNXT/mRemoteNXT-VNC.log`. See [VNC](VNC.md#logging). |
| Hide server names and addresses in the log (VNC) | on | As at RDP, the name a server gives itself included. Can be changed only while this logging is on, and keeps its value when it is off. |

## External tools

The commands that can be run on a connection. See [External tools](External-Tools.md).

## The settings file

**File › Export Settings…** writes the settings to an XML file, `confSettings.xml` unless you name it otherwise, and **File › Import Settings…** reads one back, so that after a reinstall, or on another Mac, the app is set up as before without going through every page again.

The file holds every setting on these pages, the remembered certificates and servers, the external tools with their command lines as they are, and the Quick Connect history, in clear text. The master passwords are not in it: they stay in the Keychain, one per configuration file. It is laid out like a configuration file, one element per page with its settings as attributes:

```xml
<mRemoteNXTSettings ConfVersion="1.0" App="…" Saved="…">
  <General Language="auto" RestoreWindows="true" RestoreSessions="true" DoubleClickWithTab="reconnectEnded" ShowWhatsNewAfterUpdate="true" />
  <Appearance UIFontSize="13" RowHeight="22" ShowProtocol="false" TabHoverPreview="false" FullScreenMenuBar="system" />
  <Saving AutosaveMinutes="5" BackupKeepCount="10" ConnectionsFolder="/Users/you/Sync/mRemoteNXT" />
  <!-- one element for each page of Settings -->
  <RDPCertificates ServerVerification="ask">
    <Remembered>
      <Certificate Server="rdp01.example:3389" Fingerprint="3F:A2:…" Subject="rdp01.example" Trusted="2026-12-12T10:41:07+02:00" NotAfter="2027-06-30T23:59:59+03:00" />
    </Remembered>
    <RememberedServers>
      <Server Address="old01.example:3389" Certificate="false" Since="2026-12-12T10:41:07+02:00" />
    </RememberedServers>
  </RDPCertificates>
  <VNCAdvanced DiagnosticLogging="false" LogHideServers="true">
    <Remembered>
      <Server Address="mac01.example:5900" Certificate="false" Since="2026-12-12T10:41:07+02:00" />
    </Remembered>
  </VNCAdvanced>
  <ExternalTools>
    <Tool Name="Ping" CommandLine="ping -c 5 %Host%" />
  </ExternalTools>
  <QuickConnect Protocol="SSH2">
    <Entry Protocol="SSH2" Address="admin@server01" />
  </QuickConnect>
</mRemoteNXTSettings>
```

Because the remembered certificates and servers are in it, whoever can change the file can make the app connect without asking to a server that shows another certificate, or send a password to one that shows none. Keep it where only you can write, which matters most in a synced folder.

**Save the settings to a folder**, under Saving, keeps such a file up to date the way a configuration is saved. Turned on, it asks for a folder and saves the settings in it as `confSettings.xml` at once. When the folder already holds a `confSettings.xml` with other settings, a sheet shows what differs and asks first: **Cancel** leaves everything as it is, **Keep the current settings** writes the ones in use over the file, which goes to `backups/` first, and **Import** applies the file's settings and keeps saving them there. After that the file is written at the autosave interval when a setting has changed since the last write, and when the app quits; with autosave off, only when the app quits. Each write first copies the file into `backups/` inside the folder, as many copies as **Backup copies to keep**, and a configuration file in the same folder keeps its own copies apart. The row under the switch shows the folder and when the file was last written. When the folder is not there, a disk that was ejected or a share that is not mounted, the row turns red, and the file is written as soon as the folder is back.

Importing shows what would change before anything does: the settings that differ, page by page, with the value now and the one in the file. Settings missing from the file are left as they are. A setting this version does not have, a value it does not know, or a folder that is not on this Mac is listed under **Not applied**, with the reason, and left as it is too. For a `confSettings.xml` that is not in a `backups` folder, **Keep saving the settings in this folder**, on unless you clear it, makes its folder the one the settings are saved in. Before the import, the settings in use are written into `backups/` next to the file, so importing that copy undoes the import.

Two Macs can keep the same file, in a synced folder for instance. Each one writes its own settings, the last write is the one in the file, and the version it replaced is in `backups/`.

## The connection files folder

**Connection files**, under Saving, names the folder the configuration in the front window is saved in. **Choose…** asks for a folder, then for a confirmation, and moves the file there together with what the app remembers under its path: the master password kept in the Keychain, the folders open in the tree, the sessions to reopen and its place among the files reopened at launch. Its next copies go to `backups/` inside the new folder, and the old ones stay where they were. The other windows keep their files where they are, and choosing the old folder moves the file back. **New configuration…** and **Open confCons.xml…** start in this folder.

When the folder already holds a file of that name, you can open that one instead, or replace it with the configuration in the front window; the file it replaces goes to `backups/` there first. With no file open in any window, as after a reinstall, choosing a folder that holds a `confCons.xml` opens it, and so does importing a settings file that names the folder.

The folder is in the settings file; on a Mac where it does not exist, the import lists it under **Not applied**. When it is not there, a disk that was ejected or a share that is not mounted, its row turns red, and the configuration cannot be saved until it is back.
