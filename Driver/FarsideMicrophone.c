// A virtual microphone: whatever is played into its output comes out of its input.
// The helper plays the iPad's microphone into it, and apps on the Mac choose it as their microphone.
// It runs inside macOS's audio driver host, so it has no files, network or preferences of its own.
#include <CoreAudio/AudioServerPlugIn.h>
#include <mach/mach_time.h>
#include <stdatomic.h>
#include <string.h>

enum { kDevice = 2, kInput = 3, kOutput = 4 };
#define RATE 48000.0
#define RING 65536                  // frames, a little over a second
#define PERIOD 16384                // frames between clock time stamps
#define SAFETY 256                  // frames a reader keeps behind the writer
// Where a frame sits in the ring. Unsigned, so that a time before the start stays inside it.
#define AT(t) (((UInt64)(t) & (RING - 1)) * 2)

static float ring[RING * 2];
static _Atomic SInt64 writtenEnd;   // the sample time after the last frame written
static _Atomic UInt32 running;
static UInt64 anchor, ticks;
static double ticksPerPeriod;

static AudioStreamBasicDescription format(void) {
    AudioStreamBasicDescription f = { RATE, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked, 8, 1, 8, 2, 32, 0 };
    return f;
}

#define PUT(type, ...) do { type value[] = { __VA_ARGS__ }; *size = sizeof value; memcpy(out, value, sizeof value); return 0; } while (0)
#define NOTHING do { *size = 0; return 0; } while (0)

// Every property of every object. `out` has room for 128 bytes, more than any of them needs.
static OSStatus property(AudioObjectID object, const AudioObjectPropertyAddress *at, UInt32 qualifierSize, const void *qualifier, void *out, UInt32 *size) {
    Boolean input = at->mScope == kAudioObjectPropertyScopeInput, output = at->mScope == kAudioObjectPropertyScopeOutput;
    if (object == kAudioObjectPlugInObject) switch (at->mSelector) {
        case kAudioObjectPropertyBaseClass: PUT(AudioClassID, kAudioObjectClassID);
        case kAudioObjectPropertyClass: PUT(AudioClassID, kAudioPlugInClassID);
        case kAudioObjectPropertyOwner: PUT(AudioObjectID, kAudioObjectUnknown);
        case kAudioObjectPropertyManufacturer: PUT(CFStringRef, CFSTR("Clacks"));
        case kAudioObjectPropertyOwnedObjects:
        case kAudioPlugInPropertyDeviceList: PUT(AudioObjectID, kDevice);
        case kAudioPlugInPropertyBoxList:
        case kAudioPlugInPropertyClockDeviceList: NOTHING;
        case kAudioPlugInPropertyResourceBundle: PUT(CFStringRef, CFSTR(""));
        case kAudioPlugInPropertyTranslateUIDToDevice: {
            if (qualifierSize != sizeof(CFStringRef) || !qualifier) return kAudioHardwareBadPropertySizeError;
            CFStringRef uid = *(const CFStringRef *)qualifier;
            PUT(AudioObjectID, CFStringCompare(uid, CFSTR("FarsideMicrophone"), 0) == kCFCompareEqualTo ? kDevice : kAudioObjectUnknown);
        }
    }
    if (object == kDevice) switch (at->mSelector) {
        case kAudioObjectPropertyBaseClass: PUT(AudioClassID, kAudioObjectClassID);
        case kAudioObjectPropertyClass: PUT(AudioClassID, kAudioDeviceClassID);
        case kAudioObjectPropertyOwner: PUT(AudioObjectID, kAudioObjectPlugInObject);
        case kAudioObjectPropertyName: PUT(CFStringRef, CFSTR("Clacks Microphone"));
        case kAudioObjectPropertyManufacturer: PUT(CFStringRef, CFSTR("Clacks"));
        case kAudioDevicePropertyDeviceUID: PUT(CFStringRef, CFSTR("FarsideMicrophone"));
        case kAudioDevicePropertyModelUID: PUT(CFStringRef, CFSTR("FarsideMicrophone:1"));
        case kAudioDevicePropertyTransportType: PUT(UInt32, kAudioDeviceTransportTypeVirtual);
        case kAudioDevicePropertyRelatedDevices: PUT(AudioObjectID, kDevice);
        case kAudioDevicePropertyClockDomain: PUT(UInt32, 0);
        case kAudioDevicePropertyDeviceIsAlive: PUT(UInt32, 1);
        case kAudioDevicePropertyDeviceIsRunning: PUT(UInt32, atomic_load(&running) > 0);
        // A microphone only: it is never offered as where the Mac's own sound should go.
        case kAudioDevicePropertyDeviceCanBeDefaultDevice: PUT(UInt32, input);
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: PUT(UInt32, 0);
        case kAudioDevicePropertySafetyOffset: PUT(UInt32, SAFETY);
        case kAudioDevicePropertyLatency:
        case kAudioDevicePropertyIsHidden: PUT(UInt32, 0);
        case kAudioDevicePropertyNominalSampleRate: PUT(Float64, RATE);
        case kAudioDevicePropertyAvailableNominalSampleRates: PUT(AudioValueRange, { RATE, RATE });
        case kAudioDevicePropertyZeroTimeStampPeriod: PUT(UInt32, PERIOD);
        case kAudioDevicePropertyPreferredChannelsForStereo: PUT(UInt32, 1, 2);
        case kAudioObjectPropertyControlList: NOTHING;
        case kAudioDevicePropertyStreams:
        case kAudioObjectPropertyOwnedObjects:
            if (input) PUT(AudioObjectID, kInput);
            if (output) PUT(AudioObjectID, kOutput);
            PUT(AudioObjectID, kInput, kOutput);
    }
    if (object == kInput || object == kOutput) switch (at->mSelector) {
        case kAudioObjectPropertyBaseClass: PUT(AudioClassID, kAudioObjectClassID);
        case kAudioObjectPropertyClass: PUT(AudioClassID, kAudioStreamClassID);
        case kAudioObjectPropertyOwner: PUT(AudioObjectID, kDevice);
        case kAudioObjectPropertyOwnedObjects: NOTHING;
        case kAudioStreamPropertyIsActive: PUT(UInt32, 1);
        case kAudioStreamPropertyDirection: PUT(UInt32, object == kInput);
        case kAudioStreamPropertyTerminalType: PUT(UInt32, object == kInput ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeSpeaker);
        case kAudioStreamPropertyStartingChannel: PUT(UInt32, 1);
        case kAudioStreamPropertyLatency: PUT(UInt32, 0);
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat: PUT(AudioStreamBasicDescription, format());
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyAvailablePhysicalFormats: PUT(AudioStreamRangedDescription, { format(), { RATE, RATE } });
    }
    return kAudioHardwareUnknownPropertyError;
}

static Boolean hasProperty(AudioServerPlugInDriverRef d, AudioObjectID object, pid_t pid, const AudioObjectPropertyAddress *at) {
    UInt8 data[128];
    UInt32 size = 0;
    CFStringRef none = CFSTR("");
    return property(object, at, sizeof none, &none, data, &size) == 0;
}

// The few things the host may set all have one value, so setting them changes nothing.
static OSStatus isSettable(AudioServerPlugInDriverRef d, AudioObjectID object, pid_t pid, const AudioObjectPropertyAddress *at, Boolean *settable) {
    if (!hasProperty(d, object, pid, at)) return kAudioHardwareUnknownPropertyError;
    AudioObjectPropertySelector s = at->mSelector;
    *settable = s == kAudioDevicePropertyNominalSampleRate || s == kAudioStreamPropertyIsActive || s == kAudioStreamPropertyVirtualFormat || s == kAudioStreamPropertyPhysicalFormat;
    return 0;
}

static OSStatus getSize(AudioServerPlugInDriverRef d, AudioObjectID object, pid_t pid, const AudioObjectPropertyAddress *at, UInt32 qualifierSize, const void *qualifier, UInt32 *size) {
    UInt8 data[128];
    CFStringRef none = CFSTR("");
    return property(object, at, qualifier ? qualifierSize : sizeof none, qualifier ? qualifier : &none, data, size);
}

static OSStatus getData(AudioServerPlugInDriverRef d, AudioObjectID object, pid_t pid, const AudioObjectPropertyAddress *at, UInt32 qualifierSize, const void *qualifier, UInt32 room, UInt32 *size, void *out) {
    UInt8 data[128];
    UInt32 full = 0;
    OSStatus status = property(object, at, qualifierSize, qualifier, data, &full);
    if (status) return status;
    // Lists may be asked for in part. Everything else needs room for the whole value.
    Boolean list = at->mSelector == kAudioObjectPropertyOwnedObjects || at->mSelector == kAudioDevicePropertyStreams || at->mSelector == kAudioPlugInPropertyDeviceList || at->mSelector == kAudioDevicePropertyRelatedDevices;
    if (room < full && !list) return kAudioHardwareBadPropertySizeError;
    *size = room < full ? room / sizeof(AudioObjectID) * sizeof(AudioObjectID) : full;
    memcpy(out, data, *size);
    return 0;
}

static OSStatus setData(AudioServerPlugInDriverRef d, AudioObjectID object, pid_t pid, const AudioObjectPropertyAddress *at, UInt32 qualifierSize, const void *qualifier, UInt32 size, const void *data) {
    Boolean settable = false;
    OSStatus status = isSettable(d, object, pid, at, &settable);
    if (status) return status;
    return settable ? 0 : kAudioHardwareUnsupportedOperationError;
}

static OSStatus startIO(AudioServerPlugInDriverRef d, AudioObjectID device, UInt32 client) {
    if (atomic_fetch_add(&running, 1) == 0) {           // the first app to use it: the clock starts again
        memset(ring, 0, sizeof ring);
        atomic_store(&writtenEnd, 0);
        anchor = mach_absolute_time();
        ticks = 0;
    }
    return 0;
}

static OSStatus stopIO(AudioServerPlugInDriverRef d, AudioObjectID device, UInt32 client) {
    if (atomic_load(&running) > 0) atomic_fetch_sub(&running, 1);
    return 0;
}

static OSStatus zeroTimeStamp(AudioServerPlugInDriverRef d, AudioObjectID device, UInt32 client, Float64 *sampleTime, UInt64 *hostTime, UInt64 *seed) {
    // Worked out from the time, so that nothing is left to catch up after the Mac has slept.
    UInt64 now = mach_absolute_time();
    if (now > anchor) ticks = (UInt64)((now - anchor) / ticksPerPeriod);
    *sampleTime = (Float64)ticks * PERIOD;
    *hostTime = anchor + (UInt64)(ticks * ticksPerPeriod);
    *seed = 1;
    return 0;
}

static OSStatus willDo(AudioServerPlugInDriverRef d, AudioObjectID device, UInt32 client, UInt32 operation, Boolean *will, Boolean *inPlace) {
    *will = operation == kAudioServerPlugInIOOperationReadInput || operation == kAudioServerPlugInIOOperationWriteMix;
    *inPlace = true;
    return 0;
}

// Called on the audio thread: no locks and no memory work.
static OSStatus doIO(AudioServerPlugInDriverRef d, AudioObjectID device, AudioObjectID stream, UInt32 client, UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo *cycle, void *main, void *secondary) {
    float *samples = main;
    SInt64 end = atomic_load(&writtenEnd);
    if (operation == kAudioServerPlugInIOOperationWriteMix) {
        SInt64 start = (SInt64)cycle->mOutputTime.mSampleTime;
        // Silence whatever was skipped, so an older sound is not heard again.
        for (SInt64 t = start - RING > end ? start - RING : end; t < start; t++) ring[AT(t)] = ring[AT(t) + 1] = 0;
        for (UInt32 i = 0; i < frames; i++) memcpy(&ring[AT(start + i)], &samples[i * 2], 2 * sizeof(float));
        atomic_store(&writtenEnd, start + frames);
    } else if (operation == kAudioServerPlugInIOOperationReadInput) {
        SInt64 start = (SInt64)cycle->mInputTime.mSampleTime;
        for (UInt32 i = 0; i < frames; i++) {
            SInt64 t = start + i;
            if (t >= 0 && t < end && t >= end - RING) memcpy(&samples[i * 2], &ring[AT(t)], 2 * sizeof(float));
            else samples[i * 2] = samples[i * 2 + 1] = 0;
        }
    }
    return 0;
}

static HRESULT queryInterface(void *d, REFIID iid, LPVOID *out);
static ULONG addRef(void *d) { return 1; }      // it lives as long as the process that loaded it
static ULONG release(void *d) { return 1; }

static OSStatus initialize(AudioServerPlugInDriverRef d, AudioServerPlugInHostRef host) {
    mach_timebase_info_data_t base;
    mach_timebase_info(&base);
    ticksPerPeriod = 1e9 * base.denom / base.numer / RATE * PERIOD;
    return 0;
}

static OSStatus createDevice(AudioServerPlugInDriverRef d, CFDictionaryRef description, const AudioServerPlugInClientInfo *client, AudioObjectID *device) { return kAudioHardwareUnsupportedOperationError; }
static OSStatus destroyDevice(AudioServerPlugInDriverRef d, AudioObjectID device) { return kAudioHardwareUnsupportedOperationError; }
static OSStatus deviceClient(AudioServerPlugInDriverRef d, AudioObjectID device, const AudioServerPlugInClientInfo *client) { return 0; }
static OSStatus configurationChange(AudioServerPlugInDriverRef d, AudioObjectID device, UInt64 action, void *info) { return 0; }
static OSStatus ioOperation(AudioServerPlugInDriverRef d, AudioObjectID device, UInt32 client, UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo *cycle) { return 0; }

static AudioServerPlugInDriverInterface functions = {
    NULL, queryInterface, addRef, release, initialize, createDevice, destroyDevice, deviceClient, deviceClient,
    configurationChange, configurationChange, hasProperty, isSettable, getSize, getData, setData,
    startIO, stopIO, zeroTimeStamp, willDo, ioOperation, doIO, ioOperation
};
static AudioServerPlugInDriverInterface *table = &functions;
static AudioServerPlugInDriverRef driver = &table;

static HRESULT queryInterface(void *d, REFIID iid, LPVOID *out) {
    CFUUIDRef wanted = CFUUIDCreateFromUUIDBytes(NULL, iid);
    Boolean ours = CFEqual(wanted, IUnknownUUID) || CFEqual(wanted, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(wanted);
    *out = ours ? driver : NULL;
    return ours ? S_OK : E_NOINTERFACE;
}

// Named in Info.plist.
__attribute__((visibility("default")))
void *FarsideMicrophoneCreate(CFAllocatorRef allocator, CFUUIDRef type) {
    return CFEqual(type, kAudioServerPlugInTypeUUID) ? driver : NULL;
}
