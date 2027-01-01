# Credentials

A connection's user name, domain and password are under **Credentials** in the editor. A folder can hold them for every connection inside it, through [inheritance](Connections.md#folders-and-inheritance).

The editor can copy, paste, show and hide the password. **Copy password** is also in the connection's context menu and in the status bar under the tree.

## Master password

Passwords in `confCons.xml` are encrypted with a master password, the same way mRemoteNG does it (PBKDF2-HMAC-SHA1 and AES-256-GCM).

mRemoteNG's default master password is public, so a file that uses it protects nothing: anyone holding it can read every password. To set your own, open **Settings › Passwords › Master password › Change…**. It applies to the file in the frontmost window and is written when you save. Every stored password is encrypted again with the new one, and mRemoteNG on Windows will ask for it too. If you lose it, the passwords cannot be recovered. **Remove protection** goes back to the default.

A file with its own master password asks for it when it opens. **Remember in my keychain** stores it in the macOS keychain, so the next opening does not ask. Files encrypted as a whole, not only their passwords, open the same way.

A file last saved by mRemoteNG 1.75 or older uses the old encryption. Passwords that do not decrypt with the master password are left empty, and the app says how many, so that mRemoteNG can still read the file.

## 1Password

A connection, a folder or a Remote Desktop Gateway can take its credentials from a 1Password item instead of the file, with mRemoteNG's own attributes. The 1Password command line tool, `op`, reads the item each time the connection opens, and 1Password asks you to approve. Nothing read is kept or written to the file.

### Setting it up

1. Install `op`, with `brew install 1password-cli` or [from 1Password](https://developer.1password.com/docs/cli/get-started/).
2. In 1Password, **Settings › Developer**, turn on **Integrate with 1Password CLI**.
3. For items that are SSH keys, turn on the **SSH agent** there as well.

Settings shows whether `op` is found.

### Choosing an item

Under **Credentials**, set **Source** to **1Password** and choose the item with **Choose…**, or type its reference as `op://vault/item`. The list starts with the items that have the connection's host as a website or in their name, the best of them selected, and you can search all of them by name or website. **Check** reads it once to see that it works. The user name and domain in the editor are used only when the item has none.

When you switch a connection to 1Password, the password still in the file stays there, encrypted and unused, until you delete it with **Delete it**.

### When the connection opens

The tab shows **Reading from 1Password…** while 1Password waits for your approval. If reading fails, the tab says why and offers **Try again** or **Use the password in the file**.

### SSH keys from 1Password

When the item is an SSH key, the app hands `ssh` only the public key, and the 1Password SSH agent signs with the private one, which never leaves 1Password. This helps when the agent holds many keys and servers refuse after too many attempts.

Reading an item through `op` takes about two seconds, which the tab waits for on every connect. An SSH key item is read only once: the app keeps its public key, user name and title in `~/Library/Application Support/mRemoteNXT/1password-keys.json` (readable only by you), and from then on connects at once, after a restart too. The item's password and private key are never kept. Behind each connection the item is read again, so a change made in 1Password is used from the next connect on, and an item that can no longer be read is forgotten.

The kept key is used only while the 1Password SSH agent is on. Then the key logs on without the item's password; if the server refuses the key, `ssh` asks for the password in the tab. With the agent off, the item is read through `op` as before, and its password is used. Items without an SSH key, such as logins, are read through `op` on every connect.

### Limits

mRemoteNG 1.76, which writes schema 2.6, does not know the 1Password attributes and drops them when it saves the file.
