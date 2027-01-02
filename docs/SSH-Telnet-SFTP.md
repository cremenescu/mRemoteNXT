# SSH, Telnet and SFTP

## How sessions run

SSH and Telnet tabs run the system's own `ssh` and `telnet` in a terminal inside the tab, so your `~/.ssh/config`, keys and agent all apply as they do in Terminal.

The keys of the servers are kept apart from Terminal's, in `~/Library/Application Support/mRemoteNXT/known_hosts`. A server the app has not been to before is taken without a question. One whose key has changed is refused, and `ssh` says which line of the file to delete if you know why it changed. Jump hosts are checked as in Terminal, against `~/.ssh/known_hosts`, and `ssh` asks about a new one.

The name of a server or a user can mean something else to `ssh` and `sftp`: an option, a command, a file to fetch. A connection file from somebody else could hold such a name, so it is not given to them, and the tab says which one it was.

macOS no longer includes `telnet`; install it with `brew install telnet`. The app finds it where Homebrew puts it, and a Telnet tab says so when it is missing.

Telnet is not encrypted: the password and everything else in the session cross the network as they are, and nothing says which computer answers. Use it for devices that have nothing better, on a network you trust.

A password stored for the connection is typed for you when `ssh` asks for it, once, while the session is signing in. Nothing extra needs installing for that.

## When a session ends

The tab stays, with what the terminal showed and a red light on its icon; **Reconnect** in its menu starts the session again in the same tab. **Close tab on exit** in Settings, under **SSH · Telnet › Disconnect**, closes the tab instead: always, or only on a clean exit, when the session ended normally, as after `exit` or logout. A connection that could not be made, was refused or broke then keeps its tab, with the reason in it. Telnet cannot tell a broken connection from a logout, so there every end after connecting counts as clean.

### When the server goes away

A server that is switched off, or a network that drops, does not tell `ssh`, and the tab can go on looking connected: for about two hours, when you do not type in it. With **End the session when the server stops answering** on, `ssh` asks the server every 30 seconds whether it is still there and ends the session after three questions without an answer, so the light turns red within two minutes. The price is that a longer interruption, such as a router restarting, also ends sessions that would have come back by themselves. It takes the place of `ServerAliveInterval` and `ServerAliveCountMax` in your `~/.ssh/config`.

## The terminal

- **Copy on select** and **right-click to paste**, as in PuTTY.
- ⌘= and ⌘- make the text larger or smaller; the default size is in [Settings](Settings.md).
- Themes (Default, Solarized, Dracula and others), scrollback length, cursor blink and the Option key are in Settings.
- With **Update tab title from terminal** on, a program that sets the window title (OSC 0/1/2) renames the tab.

### The Option key

By default Option types the characters your keyboard layout puts on it, which matters on layouts where Option gives `@`, `[` or `{`. **Use Option as Meta key** makes Option send an ESC prefix instead, as Emacs and readline expect. Option with an arrow moves by word; with that setting on it goes out as Alt with the arrow instead, and what that does is up to the shell.

## SFTP

Right-click an SSH connection and choose **Transfer files (SFTP)**. It opens `sftp` with the same host, user and port in a new tab.

## Keys and agents

Keys work as they do for `ssh` in Terminal. With 1Password, an SSH key item can be used through the 1Password SSH agent; see [Credentials](Credentials.md#ssh-keys-from-1password).
