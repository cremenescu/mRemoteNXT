# Troubleshooting

## RDP

**Nothing happens when I type in PowerShell, while cmd.exe works.** PowerShell reads raw keyboard input and ignores keys sent as characters. Turn on **Send keystrokes as key positions (RDP)** in [Settings](Settings.md); it is on by default.

**The session types the wrong characters.** Windows could not match the Mac keyboard layout to one of its own. The tab says so when it happens. ABC or U.S. work everywhere; otherwise turn off **Send keystrokes as key positions**, and keys go as characters.

**⌘W closes the tab when I wanted Ctrl+W in Windows.** Turn off **⌘W closes the tab** in Settings.

**Files copied in Windows do not paste into the Finder.** Allow the file provider once: **System Settings › General › Login Items & Extensions › File Providers › mRemoteNXT**. See [RDP](RDP.md#copying-files-from-windows-to-the-mac).

**A file copy from Windows fails.** Usually another program in Windows has the file open, such as a database in use, or something else was copied in the meantime. The copy also fails if the session closes or stops answering.

**The app asks whether to connect without TLS.** The computer has only the old RDP encryption and no certificate, so the Mac cannot tell whether it is the right one. That is usual for Windows Server 2003 and for an xrdp server without a certificate. See [RDP](RDP.md#a-server-without-tls).

**The connection fails and I need details.** Turn on **Diagnostic logging (RDP)** in Settings, under **RDP › Advanced**, connect again, and attach `~/Library/Logs/mRemoteNXT/mRemoteNXT.log` to the issue. The names of servers and files are hidden in it, unless you chose otherwise in Settings, but look through it first all the same. [RDP](RDP.md#logging) says what is left out.

## VNC

**A Mac refuses the connection.** A Mac with only its own sign-in needs the Mac account's user name in the connection; add it under Credentials.

**The app asks whether to send the password.** The server shows no certificate, so the Mac cannot tell whether it is the right computer. That is usual for a Mac's Screen Sharing and for UltraVNC's Windows logon. See [VNC](VNC.md#a-server-without-a-certificate).

**A server with TLS is refused.** The Mac does not trust its certificate. Trust the certificate in Keychain Access. Without TLS the server can still be used, but the session is [not encrypted](VNC.md#what-is-encrypted).

**The connection does not open and the tab mentions a proxy.** VNC through a proxy is not supported yet.

**The connection fails and I need details.** Turn on **Diagnostic logging (VNC)** in Settings, under **VNC › Advanced**, connect again, and attach `~/Library/Logs/mRemoteNXT/mRemoteNXT-VNC.log` to the issue. The names of servers are hidden in it, unless you chose otherwise in Settings, but look through it first all the same. [VNC](VNC.md#logging) says what is left out.

## SSH and Telnet

**A Telnet tab says telnet was not found.** macOS no longer includes it. Install it with `brew install telnet`, then reconnect the tab.

**A tab looks connected, but the server is gone.** Turn on **End the session when the server stops answering (SSH)** in Settings, under **SSH · Telnet › Disconnect**. See [SSH](SSH-Telnet-SFTP.md#when-the-server-goes-away).

**The Option key types the wrong thing in the terminal.** Check **Use Option as Meta key** in Settings: off for layouts that type `@`, `[` or `{` with Option, on for Emacs-style Meta.

## 1Password

**"op, the 1Password command line tool, was not found."** Install it (`brew install 1password-cli`), then **Check again** in Settings.

**"op cannot reach 1Password."** Start 1Password and turn on **Integrate with 1Password CLI** in its **Settings › Developer**.

**The item is an SSH key and the connection fails.** Turn on the 1Password SSH agent in **Settings › Developer**.

**It still fails.** macOS may be holding the data back: **System Settings › Privacy & Security › Files & Folders › mRemoteNXT › Data shared by 1Password**.

## Files and passwords

**The file asks for a master password.** It was protected with its own master password in mRemoteNG or here. Without it, connections have no usable passwords. See [Credentials](Credentials.md#master-password).

**Some passwords are empty after opening an old file.** Files saved by mRemoteNG 1.75 or older use an older encryption, and passwords that do not decrypt are left empty. The app says how many.

**I want an earlier version of the file back.** Every save first copies the previous version to `backups/` next to the file, with the date and time in its name.

## Updates

**What's new says the release notes could not be fetched.** They are read from GitHub, so this is usually a missing network. **Try again** or **Read on GitHub**.

## Reporting a bug

Open an [issue](https://github.com/cremenescu/mRemoteNXT/issues/new/choose) with the macOS version, the mRemoteNXT version (**Help › About mRemoteNXT**) and the steps that lead to the problem. For a crash, attach the report from `~/Library/Logs/DiagnosticReports/mRemoteNXT_*.ips`. Security problems go through [SECURITY.md](../SECURITY.md), not a public issue.
