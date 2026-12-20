/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

// What the diagnostic logs leave out, FreeRDP's (RDPCore.c) and LibVNCClient's (VNCCore.c). They
// are asked for in public issues, and the libraries write into them who logs on, to which
// servers, and which files go back and forth.
//
// The account of an RDP session, what the session can be picked up again with, and the chat of a
// VNC server never go in. The names and addresses of servers, and the names of files, folders and
// sound outputs on this Mac, stay out unless the user wants them in (Settings > RDP > Advanced,
// VNC > Advanced). What a VNC server calls itself is its name, whole, even when there is an
// account in it. In their place goes a label with a number, "<server 1>", the same one every time
// and in both logs, so they can still be followed.

#ifndef LOGPRIVACY_H
#define LOGPRIVACY_H

#include <stdbool.h>
#include <stdio.h>

typedef enum { LOGPRIVACY_RDP, LOGPRIVACY_VNC, LOGPRIVACY_LOGS } LogPrivacyLog;

/// What a log leaves out besides the account: the servers, the files and whatever else has a
/// name on this Mac. Both are, until this is called.
void logprivacy_set_hidden(LogPrivacyLog log, bool servers, bool files);

/// A server a session goes to, or through. From here on its name is found in every message. An
/// address is found without this.
void logprivacy_add_server(const char *name);

/// Writes a message without what is to be left out. `format` is the printf format it was made
/// from, which says what the values in it are; NULL when that is not known. A newline at the end
/// of the format is not looked at: the message comes without it, and goes out without it.
/// Returns how long it came out.
int logprivacy_write(LogPrivacyLog log, FILE *out, const char *text, const char *format);

#endif
