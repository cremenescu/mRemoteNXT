/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

@class VNCClient;

/// Every method is called on the main thread.
@protocol VNCClientDelegate <NSObject>
/// serverIsMac: the server is Apple's Screen Sharing / Remote Management.
- (void)vncClient:(VNCClient *)client didConnectWithWidth:(int)width height:(int)height
      desktopName:(NSString *)desktopName serverIsMac:(BOOL)serverIsMac;
/// The whole desktop, opaque. The size can change during the session.
- (void)vncClient:(VNCClient *)client didUpdateImage:(CGImageRef)image;
/// `reason` is a localization key ("VNC.Reason.*") when the cause is known; `error` is
/// LibVNCClient's own wording. Both nil = the user closed it.
- (void)vncClient:(VNCClient *)client didDisconnectWithError:(nullable NSString *)error
           reason:(nullable NSString *)reason;
@optional
/// The remote pointer changed shape. `hotSpot` is in image pixels, top-left origin.
- (void)vncClient:(VNCClient *)client didUpdateCursor:(CGImageRef)image hotSpot:(CGPoint)hotSpot;
/// Text the server put on its clipboard.
- (void)vncClient:(VNCClient *)client didReceiveClipboardText:(NSString *)text;
/// Asked before anything made from the password goes to the server, which waits for `reply`.
/// `verified`: it has proved who it is, with a certificate this Mac trusts. `sent`: the logon
/// hands it the password itself, and not only an answer worked out from it, as the classic VNC
/// one does. NO ends the connection, with nothing of the password sent. Without this method, a
/// server that is not verified does not get the password. Asked again when the server hung up
/// before a YES, which has the connection made once more.
- (void)vncClient:(VNCClient *)client willLogOnVerified:(BOOL)verified passwordSent:(BOOL)sent
            reply:(void (^)(BOOL allow))reply;
@end

/// Wrapper around LibVNCClient: connects on its own thread and hands the delegate the
/// desktop as a CGImage at each change, at most every 16 ms.
@interface VNCClient : NSObject

@property (nonatomic, weak) id<VNCClientDelegate> delegate;

/// The server it connects to, whatever has become of the connection it was made from.
@property (nonatomic, readonly, copy) NSString *host;
@property (nonatomic, readonly) int port;

/// Writes LibVNCClient's messages to <directory>/mRemoteNXT-VNC.log while enabled.
+ (void)setDiagnosticLogging:(BOOL)enabled directory:(NSString *)directory;

/// Whether that log leaves out the names and addresses of servers from now on. It does until
/// this is called.
+ (void)setLogHidesServers:(BOOL)servers;

/// encodings: LibVNCClient's list of encoding names, preferred first. windowsLogon: the
/// server is logged on to with a Windows account (UltraVNC MS-Logon II) instead of the
/// VNC password.
- (instancetype)initWithHost:(NSString *)host
                        port:(int)port
                    username:(NSString *)username
                    password:(NSString *)password
                   encodings:(NSString *)encodings
               eightBitColor:(BOOL)eightBitColor
                windowsLogon:(BOOL)windowsLogon;

- (void)start;
- (void)stop;

/// Desktop pixels; mask: 1 left, 2 middle, 4 right, 8/16 wheel up/down, 32/64 left/right.
- (void)pointerAtX:(int)x y:(int)y buttons:(int)mask;
- (void)key:(uint32_t)keysym down:(BOOL)down;
- (void)sendClipboardText:(NSString *)text;

@end

NS_ASSUME_NONNULL_END
