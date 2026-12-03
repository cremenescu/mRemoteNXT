/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

// Sound from RDP sessions: an rdpsnd device backend of our own, playing through AudioQueue.
//
// FreeRDP's built-in macOS backend ("mac") plays through AVAudioEngine, which under the
// Hardened Runtime throws an Objective-C exception on FreeRDP's sound thread. Nothing there
// catches it, so the whole app ends at the first sound the server sends. AudioQueue output
// needs no entitlement and never touches audio input.

#ifndef RDPSOUND_H
#define RDPSOUND_H

// The rdpsnd subsystem name of this backend, as in "sys:mrng".
#define RDPSOUND_SUBSYSTEM "mrng"

// Points FreeRDP's add-in lookup at this backend, for "mrng" and also for "mac", so that
// AVAudioEngine is never loaded by anything. The lookup is a single process-wide pointer
// that freerdp_client_context_new resets to FreeRDP's own, so call this after every
// context is created.
void rdpsound_register_provider(void);

#endif
