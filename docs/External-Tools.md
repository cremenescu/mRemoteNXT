# External tools

External tools are commands you run on a connection, such as `ping` or `traceroute`, as in mRemoteNG.

## Adding one

In **Settings › External tools**, choose **Add tool**, give it a name and a command. The command can use these macros, replaced with the connection's values:

`%Host%` `%Username%` `%Port%` `%Password%` `%Domain%` `%Name%`

For example: `ping -c 5 %Host%`.

## Running one

Right-click a connection and choose the tool under **External tools**. It runs in a terminal tab.

## External applications

mRemoteNG's external application connections (`IntApp`) name an external tool. In mRemoteNXT they run that tool in a terminal tab, with the connection's host, user, port and password; choose the tool under **Connection › External application**. A graphical program opens in its own window instead of inside the tab.
