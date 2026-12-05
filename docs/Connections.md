# Connections

## The editor

Open it with **Edit connection…** from the context menu, the slider button in the toolbar, or Return on a selected connection. It is laid out like System Settings: pages on the left, their fields on the right.

- **General**: name, description, icon, panel.
- **Connection**: protocol, host, port and, for SSH, the jump host.
- **Credentials**: user name, domain, password, or a [1Password item](Credentials.md#1password).
- The protocol's own pages: **RDP display**, **RDP local resources**, **RDP gateway** ([RDP](RDP.md)), **VNC display** ([VNC](VNC.md)).
- **Advanced**: every attribute in the file, read-only, with a search. It shows what the other pages do not.

Changes apply as you make them. **Discard** reverts them, and **Apply and close** keeps them; the file itself is written when you save.

Changing the protocol moves the port to the new protocol's default only if it still had the old one's default, and the editor says so.

## Folders and inheritance

A folder has no address of its own. Its fields are the defaults its connections start from.

Each field of a connection either has its own value or inherits it from the folder above. An inherited field ends in a chain and names the folder it comes from:

- click the chain to give the field its own value;
- click it again to inherit once more.

This is mRemoteNG's inheritance, read and written in the same attributes, so a file keeps it in both directions.

## Jump hosts

An SSH connection can go through another SSH connection in the same file. Under **Connection**, pick it as **Jump host**; the editor shows the route. The app runs `ssh -J` through it. A jump host whose [1Password item](Credentials.md#1password) is an SSH key signs in with that key.

If the jump host is later removed from the file, the connection is made directly and the editor says so.

## Duplicating and deleting

**Duplicate** copies a connection or a folder with everything in it, as `<name> copy`. **Delete** asks first; deleting a folder deletes what is inside it. Nothing is written to the file until you save.
