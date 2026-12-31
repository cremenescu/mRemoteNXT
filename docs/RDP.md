# RDP

RDP sessions run on FreeRDP inside the tab, with the graphics pipeline (H.264 and RemoteFX) when the server offers it, and classic bitmap updates for older servers.

## Display

Under **RDP display** in the connection editor:

- **Resolution**: **Fit to window** follows the tab as it is resized; **Smart size** keeps the tab's size at connect time and scales the picture afterwards; **Full screen**; or a fixed size.
- **Optimize RDP for Retina** (in [Settings](Settings.md)): on, Windows gets every pixel of a Retina display and scales its interface to match; off, it runs at the size in points, with a quarter of the pixels to send and everything drawn larger.
- **Scaled RDP image** (Settings): Automatic, Smooth or Sharp pixels, for when the picture is drawn at another size than it arrives in.
- **Allow the newer graphics modes, 10 to 10.7** (Settings): the server picks the version of the graphics pipeline from those it is offered. Off, that is 8 or 8.1, as in 0.10.0 and earlier; on, it may also pick one of the newer versions, which bring H.264 in full color (AVC444). If the picture of a session breaks up, try it the other way.

mRemoteNG 1.78 opens a fixed size as Smart size, and drops the fixed size when it saves the file.

## Keyboard

- The Mac keyboard layout is announced to Windows. With **Send keystrokes as key positions** on (the default), keys reach Windows as positions, which console programs such as PowerShell need. If a session types the wrong characters, Windows could not match the layout: turn the setting off and keys go as characters.
- **Left Command key** and **Right Command key**: each is one of
  - **Mac**: the key keeps the Mac's shortcuts and types nothing in the session.
  - **Ctrl**: ⌘C and ⌘V reach Windows as Ctrl+C and Ctrl+V.
  - **Windows key**: while the session is connected, every chord with the key reaches Windows as Win plus that key, Win+R, Win+E and Win+X included, and none goes to the app's menus but ⌃⌘F, which still leaves full screen. macOS keeps ⌘Tab, ⌘Space and ⌘⇧3, 4 and 5 for itself.
- **Left Command on its own opens Start**, with the left Command key set to the Windows key: pressing and releasing it with nothing else sends the Windows key on its own. Not after a key, a click or a scroll during the press. Off by default.
- **Windows key only in full screen**: a Command key set to the Windows key acts as Mac unless the session is in its own full screen.
- **Option key sends Alt**: characters your layout types with Option, such as `@`, always arrive as those characters.
- **Ctrl+Option+Delete** sends Ctrl+Alt+Del, and so does **Send Ctrl+Alt+Del** in the toolbar and in the tab's menu.
- **⌘W closes the tab**: turn it off and ⌘W reaches Windows as Ctrl+W, from a Command key set to Ctrl.
- **⌘Q quits the app**: turn it off and ⌘Q from a Command key set to Ctrl reaches Windows as Alt+F4; the app then quits from its menu.

## Local resources

Under **RDP local resources**:

- **Sound**: play on this Mac, leave on the remote computer, or do not play.
- **Share folder**: one folder of the Mac appears in Windows as a drive under `\\tsclient`, readable and writable from both sides. A connection can name its own folder; otherwise the one from Settings is used, and with none set nothing is shared.
- **Clipboard**: text and files are shared in both directions.

### Copying files from Windows to the Mac

Files copied in Explorer paste into the Finder with ⌘V. Nothing travels until you paste, and a window shows the progress.

They reach the Finder through a macOS file provider, which macOS keeps switched off until you allow it once: **System Settings › General › Login Items & Extensions › File Providers › mRemoteNXT**. The first copy that finds it off says so and offers to open System Settings.

<img src="../examples/screenshots/file-provider-prompt.png" width="279" alt="The prompt shown when the file provider is switched off">

Files copied in the Finder paste into Explorer the usual way.

## Remote Desktop Gateway

Under **RDP gateway**, with mRemoteNG's own per-connection settings:

- **Use**: Never, Always, or Detect.
- **Gateway**: the host, with a port if it is not 443 (`gateway.example.com:8443`).
- **Logon**: the same credentials as the connection, or its own, which can also come from [1Password](Credentials.md#1password).

A message the gateway shows before signing in appears in a window with Accept and Decline.

## Certificates

When this Mac does not trust the certificate of a server, or of a gateway, the app shows who it was issued to and its SHA-256 fingerprint, and asks before the password is sent. **Trust and Connect** remembers that certificate for that server, **Connect Once** does not. If the server shows another one later, the app warns before it goes on.

The app signs in to Windows with NTLM, inside the encrypted connection; it has no Kerberos. NTLM is old and weak on its own, so what protects the password is the certificate: once it has been accepted, a computer that answers in the server's place can get the password. Trust one only when you know why the Mac does not.

[Settings](Settings.md#certificates), under **RDP › Certificates**, has the choice between asking, refusing and accepting everything, and the list of what is remembered.

### A server without TLS

Some old servers have no TLS, only RDP's own encryption, which comes without a certificate: nothing says which computer it is, and one that gets in between can read the password and everything in the session. Windows Server 2003 is like that unless TLS was set up on it, and so is an xrdp server without a certificate. The first time a connection reaches such a server, the app asks before the password is sent:

- **Trust and Connect** goes on and remembers the server, so the next connections do not ask.
- **Connect Once** goes on this time only.
- **Cancel** ends the connection. Only the user name has been sent by then: it is in the first packet of every RDP connection.

A server is remembered by its address and port, whatever network the Mac is on: the same address can be another computer on another network.

A server whose certificate the Mac trusts, or whose certificate you have trusted, is remembered as well. If it comes without TLS later, the app warns before it goes on. That happens when its Remote Desktop settings were changed, and it is also what an intercepted connection looks like.

The choice in Settings is for these servers too: **Refuse when not trusted** ends the connection without a question, unless you have accepted the server before, and **Accept all without checking** lets it in without one.

## Disconnects and reconnecting

When the connection drops, the tab reconnects on its own and shows each attempt. When the server ends the session, the tab says why: signed out, idle limit, another user took the session, wrong password, expired password, account locked, host not found, port not answering.

**Close tab on disconnect** in Settings closes the tab instead of leaving it with the reason.

## Logging

**Diagnostic logging (RDP)** in Settings, under **RDP › Advanced**, writes FreeRDP's log to `~/Library/Logs/mRemoteNXT/mRemoteNXT.log`; **Show in Finder** opens the folder. Attach it to a bug report about an RDP connection.

Passwords, what you type and the text you copy are not in it. The account you are signed in with, and the codes that resume a session without the password, are cut out; logs from 0.10.0 and earlier still have them.

The names and addresses of servers are replaced with labels, such as `<server 1>` and `<private IPv4 1>`, and so are the names of copied files, shared folders and sound outputs: `<file 1>`, `<folder 1>`, `<sound output 1>`. The same name has the same label until the app quits, so the log can still be followed. The path of your home folder becomes `~`. Two switches below it in Settings put the names back: **Hide server names and addresses in the log** and **Hide file and folder names in the log**. They can be changed only while the logging is on. What is already in the log stays as it was written.

Look through the log before you post it all the same: a name can still be in a message the app does not know.

## Not supported yet

Printers, smart cards, serial ports and the microphone are not redirected. The clipboard is always shared, since `RedirectClipboard` is not read. Drive redirection is one shared folder, not whole drives.
