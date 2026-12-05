# Importing

## mRemoteNG

Open the `confCons.xml` file with **File › Open confCons.xml…**. Schemas 2.6 to 2.9 are supported, with the default master password or your own, and files encrypted as a whole. Nothing is converted: the app works on the file itself and saves it back the way the same mRemoteNG version writes it.

## .rdp files

**File › Import RDP Files…** adds one or more `.rdp` files to the tree, inside the selected folder or at the top. Passwords saved in an `.rdp` file are not carried over: Windows encrypts them for the account that saved them.

An `.rdp` file opened from the Finder, or an `rdp://` link, connects straight away without being added to the file. Import it to keep it.

## Royal TS

**File › Import Royal TS document…** reads an `.rtsz` document and adds its connections. Passwords are not imported, because Royal TS encrypts them with the document's key. The app lists what it skipped, which is whatever has no mRemoteNG equivalent.
