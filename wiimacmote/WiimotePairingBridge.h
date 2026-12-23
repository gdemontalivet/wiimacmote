//
//  WiimotePairingBridge.h
//  wiimacmote
//
//  Based on the pairing bridge from the nabekhan/YJSoft wiimacmote fork,
//  extended with configurable PIN strategies for third-party Wii Remotes.
//

#import <Foundation/Foundation.h>
#import <IOBluetooth/IOBluetooth.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WMPairingPINStrategy) {
    /// Standard Wii Remote SYNC pairing: 6-byte reversed Mac Bluetooth address.
    WMPairingPINStrategyHostAddress = 0,
    /// Temporary / 1+2 or clone pairing: 6-byte reversed remote Bluetooth address.
    WMPairingPINStrategyDeviceAddress = 1,
    /// Legacy ASCII "0000" PIN used by some third-party Wii Remote clones.
    WMPairingPINStrategyZeroes = 2
};

typedef void (^WMPairingLogHandler)(NSString *message);
typedef void (^WMPairingCompletion)(IOReturn result, NSString * _Nullable detail);
typedef void (^WMDeviceRemovalCompletion)(IOReturn result, NSString * _Nullable detail);

/// Isolates the private IOBluetooth selectors required to send a Wii Remote's
/// six-byte binary PIN. Selectors are checked at runtime so macOS changes fail
/// cleanly instead of crashing the Swift application.
@interface WMPairingBridge : NSObject <IOBluetoothDevicePairDelegate>

@property (nonatomic, strong, readonly) IOBluetoothDevice *device;
@property (nonatomic, assign, readonly) WMPairingPINStrategy pinStrategy;

- (instancetype)initWithDevice:(IOBluetoothDevice *)device
                   pinStrategy:(WMPairingPINStrategy)pinStrategy
                    logHandler:(WMPairingLogHandler)logHandler
                     completion:(WMPairingCompletion)completion NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

- (IOReturn)start;
- (void)cancel;

@end

@interface WMDeviceRemovalBridge : NSObject

+ (void)removePairingForDevice:(IOBluetoothDevice *)device
                     completion:(WMDeviceRemovalCompletion)completion;

@end

NS_ASSUME_NONNULL_END
