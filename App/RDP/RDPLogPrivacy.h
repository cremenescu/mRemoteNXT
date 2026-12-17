/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

// What the diagnostic log leaves out. The log is asked for in public issues, and FreeRDP writes
// into it who logs on, to which servers, and which files go back and forth.
//
// The account, and what a session can be picked up again with, never go in. The names and
// addresses of servers, and the names of files, folders and sound outputs on this Mac, stay out
// unless the user wants them in (Settings > RDP > Advanced). In their place goes a label with a
// number, "<server 1>", the same one every time, so the log can still be followed.

#ifndef RDPLOGPRIVACY_H
#define RDPLOGPRIVACY_H

#include <stdbool.h>
#include <stdio.h>

/// What is left out besides the account: the servers, the files and whatever else has a name on
/// this Mac. Both are, until this is called.
void rdplog_set_hidden(bool servers, bool files);

/// A server a session goes to, or through. From here on its name is found in every message. An
/// address is found without this.
void rdplog_add_server(const char *name);

/// Writes a message without what is to be left out. `format` is the printf format it was made
/// from, which says what the values in it are; NULL when that is not known. Returns how long it
/// came out.
int rdplog_write(FILE *out, const char *text, const char *format);

#endif
