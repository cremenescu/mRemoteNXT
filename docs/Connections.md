# Connections

## The editor

Open it with **Edit connection…** from the context menu, the slider button in the toolbar, or Return on a selected connection; **New connection** and **New folder** open it too. It is laid out like System Settings: pages on the left, their fields on the right.

- **General**: name, description, icon, panel.
- **Connection**: protocol, host, port and, for SSH, the jump host.
- **Credentials**: user name, domain, password, or a [1Password item](Credentials.md#1password).
- The protocol's own pages: **RDP display**, **RDP local resources**, **RDP gateway** ([RDP](RDP.md)), **VNC display** ([VNC](VNC.md)).
- **Advanced**: every attribute in the file, read-only, with a search. It shows what the other pages do not.

Changes apply as you make them. **Discard** or Escape reverts them, and a new connection or folder goes away with them; **Apply and close** keeps them. The file itself is written when you save.

Changing the protocol moves the port to the new protocol's default only if it still had the old one's default, and the editor says so.

## Quick Connect

The field in the toolbar connects to a host without adding it to the file, as mRemoteNG's Quick Connect does. Type `[user@]host[:port]`; an IPv6 address with a port goes in brackets (`[fe80::1]:2222`).

**Return** connects. The protocol is decided in this order:

1. `ssh://`, `rdp://`, `vnc://`, `telnet://`, `http://` or `https://` in front.
2. A standard port: 3389 RDP, 5900 VNC, 22 SSH2, 23 Telnet, 80 HTTP, 443 HTTPS.
3. The protocol the address was last used with, and failing that the one shown on the button beside the field.

Choosing a protocol from that button, or an entry from the field's list, connects nothing: it sets the protocol and, when no port is typed, writes the protocol's standard port into the field, so `10.0.0.5` becomes `10.0.0.5:3389` before Return is pressed. A port typed by hand stays; one written in by an earlier choice is replaced.

RDP and VNC ask for the user name and password first, as an `.rdp` file does; for a VNC server without a password, leave both empty. SSH without a user asks `login as:` in the terminal. The field's arrow lists the Quick Connects made before, with their protocol; **Clear history** is at the end of the protocol button's menu. A Quick Connect tab is not restored at the next launch.

With [1Password](Credentials.md#1password) set up, **Logon** above the two fields also lists the items whose website is on the host typed. The logon is typed in unless you choose an item, and the one you choose is picked again the next time you connect to the same address. SSH asks here instead of in the terminal only when there is such an item.

## Folders and inheritance

A folder has no address of its own. Its fields are the defaults its connections start from.

Each field of a connection either has its own value or inherits it from the folder above. An inherited field ends in a chain and names the folder it comes from:

- click the chain to give the field its own value;
- click it again to inherit once more.

This is mRemoteNG's inheritance, read and written in the same attributes, so a file keeps it in both directions.

## Jump hosts

An SSH connection can go through another SSH connection in the same file. Under **Connection**, pick it as **Jump host**: the list has first the ones already used as jump hosts, then every SSH connection in its folder, and typing finds one by name, address or folder. The editor shows the route. The app runs `ssh -J` through it. A jump host whose [1Password item](Credentials.md#1password) is an SSH key signs in with that key. A password is typed only for the machine it was saved for; a jump host with none saved asks for it in the tab.

`ssh` passes the name of a jump host and of its user through a shell, so they can only have letters, digits and `@ . _ - + : /` in them. For a user of a Windows domain write `user@domain`. Anything else is not given to `ssh`, and the tab says which name it was.

If the jump host is later removed from the file, the connection is made directly and the editor says so.

## Duplicating and deleting

**Duplicate** copies a connection or a folder with everything in it, as `<name> copy`. **Delete** asks first; deleting a folder deletes what is inside it. Nothing is written to the file until you save.
