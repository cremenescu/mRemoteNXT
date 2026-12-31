/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

@class RDPClient;

/// One entry of the file list the remote session put on its clipboard.
@interface RDPRemoteFile : NSObject
/// Position in the remote's list: what the contents are asked by.
@property (nonatomic, readonly) uint32_t index;
/// Path relative to what was copied, exactly as the remote sent it (backslash-separated).
/// Untrusted: it comes from the server, and must be sanitised before it touches the disk.
@property (nonatomic, readonly, copy) NSString *remotePath;
@property (nonatomic, readonly) BOOL isDirectory;
/// -1 when the remote did not say.
@property (nonatomic, readonly) int64_t size;
@property (nonatomic, readonly, nullable) NSDate *modified;
/// The lock keeping this list readable after the remote clipboard changes; 0 = none.
@property (nonatomic, readonly) uint32_t clipDataId;
@end

@protocol RDPClientDelegate <NSObject>
- (void)rdpClient:(RDPClient *)client didConnectWithWidth:(int)width height:(int)height;
- (void)rdpClient:(RDPClient *)client didUpdateImage:(CGImageRef)image;
/// `reason` is a localization key ("RDP.Reason.*") when the cause is known; `error` is
/// FreeRDP's wording. Both nil = the user closed it.
- (void)rdpClient:(RDPClient *)client didDisconnectWithError:(nullable NSString *)error
           reason:(nullable NSString *)reason;
@optional
/// The connection dropped and is being re-established; attempt 0 = it just dropped.
- (void)rdpClient:(RDPClient *)client isReconnectingAttempt:(int)attempt;
/// The server is too old for the graphics pipeline. Remember the host and reconnect
/// with useLegacyGraphics — this connection can no longer be changed.
- (void)rdpClientNeedsLegacyGraphics:(RDPClient *)client;
/// The remote pointer changed shape. `hotSpot` is in image pixels, top-left origin.
- (void)rdpClient:(RDPClient *)client didUpdateCursor:(CGImageRef)image hotSpot:(CGPoint)hotSpot;
/// The remote hid the pointer, or asked for the plain system arrow.
- (void)rdpClientDidHideCursor:(RDPClient *)client;
- (void)rdpClientDidResetCursor:(RDPClient *)client;
/// Files were copied in the remote session. Called on the main thread.
- (void)rdpClient:(RDPClient *)client didCopyRemoteFiles:(NSArray<RDPRemoteFile *> *)files;
/// The RD Gateway sent a message to show. Called on the main thread; call `reply` once —
/// YES to go on, NO to abandon the connection. When `consentRequired` is NO there is
/// nothing to refuse and the answer is ignored. Without this method every message is
/// accepted unseen.
- (void)rdpClient:(RDPClient *)client gatewayMessage:(NSString *)message
  consentRequired:(BOOL)consentRequired reply:(void (^)(BOOL accept))reply;
/// The TLS certificate of the server (or of the RD Gateway, when `isGateway`) has to be
/// judged before the connection goes on. `pem` is the whole chain, leaf first; host and
/// port are what was connected to. Called on the main thread; call `reply` once — YES to
/// go on, NO to refuse. Without this method every certificate is refused.
- (void)rdpClient:(RDPClient *)client verifyCertificatePEM:(NSString *)pem
             host:(NSString *)host port:(int)port isGateway:(BOOL)isGateway
            reply:(void (^)(BOOL accept))reply;
/// The server has no TLS, only RDP's own old encryption: there is no certificate to judge.
/// Asked before the password is sent, and again at each new connection of the session; host
/// and port are what was connected to. Called on the main thread; call `reply` once — YES to
/// go on, NO to refuse. Without this method every such server is refused.
- (void)rdpClient:(RDPClient *)client serverWithoutTLS:(NSString *)host port:(int)port
            reply:(void (^)(BOOL accept))reply;
@end

/// Wrapper around FreeRDP3: connects on its own thread, software GDI rendering (BGRA),
/// delivers a CGImage to the delegate on each repaint.
@interface RDPClient : NSObject

@property (nonatomic, weak) id<RDPClientDelegate> delegate;

/// Enable/disable FreeRDP diagnostic logging to <directory>/mRemoteNXT.log (DEBUG level).
+ (void)setDiagnosticLogging:(BOOL)enabled directory:(NSString *)directory;

/// What that log leaves out from now on, besides the account and the cookies of a session, which
/// are never in it: the names and addresses of servers, and the names of files, folders and
/// sound outputs. Both are left out until this is called.
+ (void)setLogHidesServers:(BOOL)servers files:(BOOL)files;

/// YES while a rotated diagnostic log is being gzipped in the background.
+ (BOOL)diagnosticLogBusy;

/// Calls `done` on the main queue once no rotated log is being gzipped, or after `seconds`.
+ (void)whenDiagnosticLogIdleWithin:(NSTimeInterval)seconds then:(void (^)(void))done;

/// One-time OpenSSL init: loads the legacy provider so NTLM (MD4) works against
/// non-AD Windows hosts. Call once at app launch, before any connection.
+ (void)initCrypto;

- (instancetype)initWithHost:(NSString *)host
                        port:(int)port
                    username:(NSString *)username
                      domain:(NSString *)domain
                    password:(NSString *)password
                       width:(int)width
                      height:(int)height
                       scale:(int)scalePercent
                   sharedFolder:(nullable NSString *)sharedFolder
             useLegacyGraphics:(BOOL)useLegacyGraphics;

/// Live numbers for the connection info window, nil when not connected. Keys: inBytes,
/// outBytes, averageRTT, baseRTT (ms), bandwidthKbps, width, height, graphicsPipeline,
/// viaGateway.
- (nullable NSDictionary<NSString *, NSNumber *> *)connectionStats;

/// Windows keyboard layout id announced to the server. Set before -start.
- (void)setKeyboardLayout:(uint32_t)klid;

/// Where the session's sound plays, as mRemoteNG's RedirectSound spells it:
/// BringToThisComputer, LeaveAtRemoteComputer or DoNotPlay (also anything else). Set before -start.
- (void)setSound:(NSString *)redirectSound;

/// Lets the server pick one of the newer versions of the graphics pipeline, 10 to 10.7, not
/// only 8 or 8.1. Set before -start.
- (void)setNewerGraphics:(BOOL)on;

/// Reach the host through an RD Gateway. Set before -start. usage: 1 = always, 2 = detect.
/// The credentials are the ones to log on to the gateway with — the connection's own when
/// sameCredentials is YES.
- (void)setGatewayHost:(NSString *)host port:(int)port usage:(int)usage
       sameCredentials:(BOOL)sameCredentials username:(NSString *)username
                domain:(NSString *)domain password:(NSString *)password;

- (void)start;
- (void)stop;
- (void)resizeToWidth:(int)width height:(int)height scale:(int)scalePercent;

// Remote clipboard files. Both BLOCK until the remote answers, one request at a time, so
// they must never be called on the main thread — the answer is delivered on the RDP thread
// and the main thread may be needed meanwhile. They fail on timeout, on a refused request,
// and when the session or its clipboard channel goes away.
- (nullable NSNumber *)sizeOfRemoteFileAtIndex:(uint32_t)index lock:(uint32_t)clipDataId
                                         error:(NSError **)error;
- (nullable NSData *)readRemoteFileAtIndex:(uint32_t)index offset:(uint64_t)offset
                                    length:(uint32_t)length lock:(uint32_t)clipDataId
                                     error:(NSError **)error;
/// Release a lock taken for a remote file list (see RDPRemoteFile.clipDataId).
- (void)unlockRemoteClipboard:(uint32_t)clipDataId;
/// Bracket a transfer of remote clipboard files. While one runs (and for a few seconds
/// after, so the files of a folder are not split by a gap), changes to the Mac clipboard are
/// held back from this session and announced once it is idle.
- (void)beginRemoteFileTransfer;
- (void)endRemoteFileTransfer;
/// The pasteboard was just written on this session's behalf; don't offer it back to the remote.
- (void)noteOwnPasteboardWrite;
/// Offers the remote what the Mac's pasteboard holds, if that changed since the last time. The
/// client does it by itself a few times a second and before every key and click; this is for a
/// caller that sees a paste coming.
- (void)offerPasteboardIfChanged;

// Semantic input (coordinates in the RDP desktop's pixel space).
- (void)mouseMoveToX:(int)x y:(int)y;
- (void)mouseButton:(int)button down:(BOOL)down x:(int)x y:(int)y; // 1=left 2=right 3=middle
- (void)scrollSteps:(int)steps x:(int)x y:(int)y;                  // + up, - down
- (void)keyChar:(uint16_t)unicode down:(BOOL)down;
- (void)keyScancode:(uint8_t)code extended:(BOOL)extended down:(BOOL)down;
- (void)keySpecial:(NSInteger)key down:(BOOL)down;                 // see RDPKey* below
/// Pause, press and release together (E1 1D 45). Nothing goes on the key's release.
- (void)keyPause;
/// The set-1 scancode of a Mac key from WinPR's table: the low byte is the code, 0x100
/// marks the E0 prefix, 0 means none.
+ (uint16_t)scancodeForMacKeyCode:(uint16_t)keyCode;

@end

// Special keys for keySpecial:
typedef NS_ENUM(NSInteger, RDPSpecialKey) {
    RDPKeyEnter = 1, RDPKeyBackspace, RDPKeyTab, RDPKeyEscape, RDPKeySpace,
    RDPKeyUp, RDPKeyDown, RDPKeyLeft, RDPKeyRight, RDPKeyDelete,
    RDPKeyShift, RDPKeyControl, RDPKeyAlt, RDPKeyCommand
};

NS_ASSUME_NONNULL_END
