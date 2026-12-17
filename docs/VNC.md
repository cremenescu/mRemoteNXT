# VNC

VNC sessions run on LibVNCClient inside the tab.

## Signing in

Under **VNC display › Authentication**:

- **VNC**: the VNC password. Toward a Mac's Screen Sharing, a connection with a user name signs in with the Mac's own account (Apple's sign-in).
- **Windows**: UltraVNC's Windows logon (MS-Logon).

VeNCrypt with TLS is supported. A server whose certificate the Mac does not trust is refused. QEMU's anonymous TLS needs a `dh-params.pem` in its credentials folder.

## Display

- **Scaling**: fit to the tab keeping proportions, free, or none (one remote pixel per point).
- **Colors**: normal or 8-bit (256 colors).
- **Encoding**: the one asked of the server first; a server without it picks another.
- **View only**.

Scaling and View only can also be changed for the open session from the tab's menu; the editor holds the value used next time.

## Keyboard and clipboard

**Command acts as Ctrl** applies to VNC too, except toward a Mac, where Command stays Command. **Send Ctrl+Alt+Del** is in the tab's menu.

With **Share the clipboard with VNC sessions** on in Settings, text copied on the Mac goes to the VNC tab on screen and text copied there comes back. Only text: files and images are not shared.

## Logging

**Diagnostic logging (VNC)** in Settings, under **VNC › Advanced**, writes LibVNCClient's messages to `~/Library/Logs/mRemoteNXT/mRemoteNXT-VNC.log`; **Show in Finder** opens the folder. Attach it to a bug report about a VNC connection.

The password, what you type and the text you copy are not in it. The name the server gives itself is, and it can hold more than the computer's name: UltraVNC adds the server's IP address, TigerVNC the account. Look through the log before you post it.

## Not supported yet

A connection set in mRemoteNG to go through a proxy is not opened; the tab says why.
