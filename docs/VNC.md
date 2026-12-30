# VNC

VNC sessions run on LibVNCClient inside the tab.

## Signing in

Under **VNC display › Authentication**:

- **VNC**: the VNC password. Toward a Mac's Screen Sharing, a connection with a user name signs in with the Mac's own account (Apple's sign-in).
- **Windows**: UltraVNC's Windows logon (MS-Logon). From 1.8.3.2 on, UltraVNC offers only the newer MS-Logon III and IV, which mRemoteNXT does not know yet: with such a server, use the VNC password.

VeNCrypt with TLS is supported. A server whose certificate the Mac does not trust is refused. QEMU's anonymous TLS needs a `dh-params.pem` in its credentials folder.

### A server without a certificate

Apple's sign-in, UltraVNC's Windows logon and TLS without a certificate do not say who is at the other end: another computer that answers in the server's place gets the user name and password. The first time a connection is about to send them to such a server, the app asks:

- **Trust and Connect** sends them and remembers the server, so the next connections do not ask.
- **Connect Once** sends them this time only.
- **Cancel** ends the connection with nothing sent.

A server is remembered by its address and port, whatever network the Mac is on: the same address can be another computer on another network.

A server that has shown a certificate the Mac trusts is remembered as well. If it comes without one later, the app warns before it goes on. That happens when the server's settings were changed, and it is also what an intercepted connection looks like.

The VNC password is not asked about: it stays on the Mac, and the server gets only an answer worked out from it.

The remembered servers are in Settings, under **VNC › Advanced**, where they can be forgotten.

### What is encrypted

Only a session over TLS is encrypted. Without it, someone who can record the connection sees everything you see and type, whichever way you signed in, and that goes for a Mac's Screen Sharing too.

The sign-in is weak as well. Only the first eight characters of a VNC password count, and the answer the server gets in its place is enough to try passwords against, as many as one likes. UltraVNC's Windows logon encrypts the user name and password, but weakly: whoever has the recording can work them out.

So use a server without TLS only on a network you trust, or through a VPN.

## Display

- **Scaling**: fit to the tab keeping proportions, free, or none (one remote pixel per point).
- **Colors**: normal or 8-bit (256 colors).
- **Encoding**: the one asked of the server first; a server without it picks another.
- **View only**.

Scaling and View only can also be changed for the open session from the tab's menu; the editor holds the value used next time.

## Keyboard and clipboard

A Command key set to **Ctrl** in Settings is Ctrl over VNC too, except toward a Mac, where Command stays Command. One set to the **Windows key** acts as **Mac** over VNC. **Send Ctrl+Alt+Del** is in the toolbar and in the tab's menu.

With **Share the clipboard with VNC sessions** on in Settings, text copied on the Mac goes to the VNC tab on screen and text copied there comes back. Only text: files and images are not shared.

## When a session ends

The tab stays and says why. **Close tab on disconnect** in Settings, under **VNC › Disconnect**, closes it instead, once the session had connected; a connection that could not be made keeps its tab.

## Logging

**Diagnostic logging (VNC)** in Settings, under **VNC › Advanced**, writes LibVNCClient's messages to `~/Library/Logs/mRemoteNXT/mRemoteNXT-VNC.log`; **Show in Finder** opens the folder. Attach it to a bug report about a VNC connection.

The password, what you type, the text you copy and the server's chat are not in it.

The names and addresses of servers are replaced with labels, such as `<server 1>` and `<private IPv4 1>`. That includes the name a server gives itself, which can hold more than the computer's name: UltraVNC adds the server's IP address, TigerVNC the account. The same name has the same label until the app quits, in the [RDP log](RDP.md#logging) too. The path of your home folder becomes `~`. To have the names in the log, turn off **Hide server names and addresses in the log**, below it in Settings. That switch can be changed only while the logging is on. What is already in the log stays as it was written.

Look through the log before you post it all the same: a name can still be in a message the app does not know.

## Not supported yet

A connection set in mRemoteNG to go through a proxy is not opened; the tab says why.
