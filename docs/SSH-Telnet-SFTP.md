# SSH, Telnet and SFTP

## How sessions run

SSH and Telnet tabs run the system's own `ssh` and `telnet` in a terminal inside the tab, so your `~/.ssh/config`, known hosts, keys and agent all apply as they do in Terminal.

macOS no longer includes `telnet`; install it with `brew install telnet`. The app finds it where Homebrew puts it, and a Telnet tab says so when it is missing.

A password stored for the connection is typed for you when `ssh` asks for it, once, while the session is signing in. Nothing extra needs installing for that.

## The terminal

- **Copy on select** and **right-click to paste**, as in PuTTY.
- ⌘= and ⌘- make the text larger or smaller; the default size is in [Settings](Settings.md).
- Themes (Default, Solarized, Dracula and others), scrollback length, cursor blink and the Option key are in Settings.
- With **Update tab title from terminal** on, a program that sets the window title (OSC 0/1/2) renames the tab.

### The Option key

By default Option types the characters your keyboard layout puts on it, which matters on layouts where Option gives `@`, `[` or `{`. **Use Option as Meta key** makes Option send an ESC prefix instead, as Emacs and readline expect. Option with an arrow moves by word either way.

## SFTP

Right-click an SSH connection and choose **Transfer files (SFTP)**. It opens `sftp` with the same host, user and port in a new tab.

## Keys and agents

Keys work as they do for `ssh` in Terminal. With 1Password, an SSH key item can be used through the 1Password SSH agent; see [Credentials](Credentials.md#ssh-keys-from-1password).
