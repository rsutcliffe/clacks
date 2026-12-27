// Drives the microphone driver as macOS would, without installing it.
// With a path argument it loads that built .driver bundle; without one it tests the source it was compiled with.
#include <CoreAudio/AudioServerPlugIn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "failed, line %d: %s\n", __LINE__, #x); exit(1); } } while (0)
void *FarsideMicrophoneCreate(CFAllocatorRef, CFUUIDRef) __attribute__((weak_import));

static AudioServerPlugInDriverRef d;

static UInt32 get(AudioObjectID object, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope, void *out) {
    AudioObjectPropertyAddress at = { selector, scope, kAudioObjectPropertyElementMain };
    UInt32 size = 0, got = 0;
    CHECK((*d)->HasProperty(d, object, 0, &at));
    CHECK((*d)->GetPropertyDataSize(d, object, 0, &at, 0, NULL, &size) == 0);
    CHECK((*d)->GetPropertyData(d, object, 0, &at, 0, NULL, size, &got, out) == 0 && got == size);
    return size;
}

int main(int argc, char **argv) {
    if (argc > 1) {
        CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)argv[1], strlen(argv[1]), true);
        CHECK(CFPlugInCreate(NULL, url));
        d = CFPlugInInstanceCreate(NULL, CFUUIDCreateFromString(NULL, CFSTR("B3FE8B24-F47C-450A-9087-05FF634B4EE5")), kAudioServerPlugInTypeUUID);
    } else {
        d = FarsideMicrophoneCreate(NULL, kAudioServerPlugInTypeUUID);
    }
    CHECK(d);
    void *again = NULL;
    CHECK((*d)->QueryInterface(d, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), &again) == 0 && again == d);
    AudioServerPlugInHostInterface host = { 0 };
    CHECK((*d)->Initialize(d, &host) == 0);

    AudioObjectID ids[4];
    CHECK(get(kAudioObjectPlugInObject, kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal, ids) == 4);
    AudioObjectID device = ids[0];
    CFStringRef name;
    get(device, kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, &name);
    CHECK(CFEqual(name, CFSTR("Clacks Microphone")));
    UInt32 yes;
    get(device, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeInput, &yes);
    CHECK(yes == 1);
    get(device, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput, &yes);
    CHECK(yes == 0);
    CHECK(get(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeGlobal, ids) == 8);
    AudioStreamBasicDescription f;
    get(ids[0], kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal, &f);
    CHECK(f.mSampleRate == 48000 && f.mChannelsPerFrame == 2 && f.mBytesPerFrame == 8);

    CHECK((*d)->StartIO(d, device, 1) == 0);
    Float64 sample; UInt64 hostTime, seed;
    CHECK((*d)->GetZeroTimeStamp(d, device, 1, &sample, &hostTime, &seed) == 0 && sample == 0 && hostTime > 0);
    float in[1024], out[1024];
    for (int i = 0; i < 1024; i++) out[i] = i;
    AudioServerPlugInIOCycleInfo cycle = { 0 };
    #define WRITE(t) (cycle.mOutputTime.mSampleTime = (t), (*d)->DoIOOperation(d, device, ids[1], 1, kAudioServerPlugInIOOperationWriteMix, 512, &cycle, out, NULL))
    #define READ(t) (cycle.mInputTime.mSampleTime = (t), memset(in, 1, sizeof in), (*d)->DoIOOperation(d, device, ids[0], 2, kAudioServerPlugInIOOperationReadInput, 512, &cycle, in, NULL))
    CHECK(WRITE(1000) == 0 && READ(1000) == 0);
    CHECK(memcmp(in, out, sizeof in) == 0);                                  // what goes in comes out
    CHECK(READ(1512) == 0 && in[0] == 0 && in[1023] == 0);                   // nothing written yet: silence
    CHECK(WRITE(65536 + 1000) == 0 && READ(65536 + 400) == 0 && in[0] == 0 && in[1023] == 0);   // a gap is silent, not the old sound
    CHECK(READ(1000) == 0 && in[0] == 0);                                    // too old to still be held
    CHECK(WRITE(-100) == 0 && READ(-100) == 0);                            // before the start: inside the buffer all the same
    usleep(800 * 1000);                                                      // two time stamps missed, as after a sleep
    CHECK((*d)->GetZeroTimeStamp(d, device, 1, &sample, &hostTime, &seed) == 0 && sample >= 2 * 16384);
    get(device, kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeInput, &yes);
    CHECK(yes > 0);
    CHECK((*d)->StopIO(d, device, 1) == 0);
    puts("microphone driver ok");
    return 0;
}
