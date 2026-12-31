# External tools

External tools are commands you run on a connection, such as `ping` or `traceroute`, as in mRemoteNG.

## Adding one

In **Settings › External tools**, choose **Add tool**, give it a name and a command. The command can use these macros, replaced with the connection's values:

`%Host%` `%Username%` `%Port%` `%Password%` `%Domain%` `%Name%`

For example: `ping -c 5 %Host%`.

A macro can go anywhere in the command, inside quotes or not, as in `echo "%Host%"` or `echo '%Name%'`. The values reach the command through environment variables and are never written into it, so whatever a configuration file holds, one someone else sent you included, is passed on as it is and never runs as a command. A program that runs its arguments as commands is the exception: `ssh` with a command for the server, `sh -c` and `eval` run what a value says, as they run anything you write there.

## Running one

Right-click a connection and choose the tool under **External tools**. It runs in a terminal tab.

## External applications

mRemoteNG's external application connections (`IntApp`) name an external tool. In mRemoteNXT they run that tool in a terminal tab, with the connection's host, user, port and password; choose the tool under **Connection › External application**. A graphical program opens in its own window instead of inside the tab.

The tools themselves are not in `confCons.xml`, only the names the connections use. With a file from Windows, add each tool here once, under the name it has there and with a command for the Mac. For connections that open their page with a tool called Chrome, that command is `open -a "Google Chrome" https://%Host%`.
