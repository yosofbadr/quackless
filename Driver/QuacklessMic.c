#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>

enum {
    kObjectID_PlugIn = kAudioObjectPlugInObject,
    kObjectID_MicDevice = 2,
    kObjectID_MicInputStream = 3,
    kObjectID_FeedDevice = 4,
    kObjectID_FeedOutputStream = 5,
};

#define SAMPLE_RATE 48000.0
#define CHANNELS 1
#define RING_FRAMES 16384U
#define RING_MASK (RING_FRAMES - 1U)
#define ZERO_TS_PERIOD 16384U
#define PREFILL_FRAMES 1024U
#define TARGET_LAG_FRAMES 1024U
#define MAX_LAG_FRAMES 3072U
#define RAMP_STEP (1.0f / 480.0f) /* 10 ms at 48 kHz */
#define CLOCK_DOMAIN 0x514D4943U /* 'QMIC' */
#define kQuacklessMicPropertyExternalMute 0x716D7574U /* 'qmut' */

#define MIC_UID CFSTR("io.github.yosofbadr.quackless.mic")
#define FEED_UID CFSTR("io.github.yosofbadr.quackless.mic.feed")
#define MODEL_UID CFSTR("io.github.yosofbadr.quackless.mic.model")
#define MIC_NAME CFSTR("Quackless Microphone")
#define FEED_NAME CFSTR("Quackless Microphone Feed")
#define MANUFACTURER CFSTR("Quackless")

static pthread_mutex_t gStateLock = PTHREAD_MUTEX_INITIALIZER;
static AudioServerPlugInHostRef gHost = NULL;
static UInt32 gRefCount = 0;

static UInt32 gMicIOClients = 0;
static UInt64 gMicAnchorHost = 0;
static UInt64 gMicSeed = 1;

static UInt32 gFeedIOClients = 0;
static UInt64 gFeedAnchorHost = 0;
static UInt64 gFeedSeed = 1;

static Float64 gHostTicksPerFrame = 0.0;

// Smooth mute gain applied directly in ReadInput so VoiceProcessingIO aggregate devices
// (WhatsApp, FaceTime, Zoom, Meet) are muted reliably even though they skip ProcessInput.
static _Atomic uint32_t gExternalMute = 0;
static Float32 gMuteGain = 1.0f;

// Lock-free SPSC ring buffer bridging the hidden output feed to the visible input microphone.
static Float32 gRing[RING_FRAMES * CHANNELS];
static _Atomic uint64_t gWriteIndex = 0;
static _Atomic uint64_t gReadIndex = 0;
static _Atomic uint32_t gFeedRunning = 0;
static _Atomic uint32_t gPrimed = 0;

static AudioStreamBasicDescription MakeFormat(void) {
    AudioStreamBasicDescription f = {0};
    f.mSampleRate = SAMPLE_RATE;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    f.mBytesPerPacket = sizeof(Float32) * CHANNELS;
    f.mFramesPerPacket = 1;
    f.mBytesPerFrame = sizeof(Float32) * CHANNELS;
    f.mChannelsPerFrame = CHANNELS;
    f.mBitsPerChannel = 32;
    return f;
}

static AudioStreamRangedDescription MakeRangedFormat(void) {
    AudioStreamRangedDescription r = {0};
    r.mFormat = MakeFormat();
    r.mSampleRateRange.mMinimum = SAMPLE_RATE;
    r.mSampleRateRange.mMaximum = SAMPLE_RATE;
    return r;
}

static Boolean IsMic(AudioObjectID id) { return id == kObjectID_MicDevice; }
static Boolean IsFeed(AudioObjectID id) { return id == kObjectID_FeedDevice; }
static Boolean IsDevice(AudioObjectID id) { return IsMic(id) || IsFeed(id); }
static Boolean IsStream(AudioObjectID id) { return id == kObjectID_MicInputStream || id == kObjectID_FeedOutputStream; }

static HRESULT QM_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface);
static ULONG QM_AddRef(void* inDriver);
static ULONG QM_Release(void* inDriver);
static OSStatus QM_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost);
static OSStatus QM_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription, const AudioServerPlugInClientInfo* inClientInfo, AudioObjectID* outDeviceObjectID);
static OSStatus QM_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID);
static OSStatus QM_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo* inClientInfo);
static OSStatus QM_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo* inClientInfo);
static OSStatus QM_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void* inChangeInfo);
static OSStatus QM_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void* inChangeInfo);
static Boolean QM_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress);
static OSStatus QM_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, Boolean* outIsSettable);
static OSStatus QM_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32* outDataSize);
static OSStatus QM_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32 inDataSize, UInt32* outDataSize, void* outData);
static OSStatus QM_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32 inDataSize, const void* inData);
static OSStatus QM_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus QM_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus QM_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, Float64* outSampleTime, UInt64* outHostTime, UInt64* outSeed);
static OSStatus QM_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, Boolean* outWillDo, Boolean* outWillDoInPlace);
static OSStatus QM_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo);
static OSStatus QM_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo, void* ioMainBuffer, void* ioSecondaryBuffer);
static OSStatus QM_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo);

static AudioServerPlugInDriverInterface gInterface = {
    NULL,
    QM_QueryInterface,
    QM_AddRef,
    QM_Release,
    QM_Initialize,
    QM_CreateDevice,
    QM_DestroyDevice,
    QM_AddDeviceClient,
    QM_RemoveDeviceClient,
    QM_PerformDeviceConfigurationChange,
    QM_AbortDeviceConfigurationChange,
    QM_HasProperty,
    QM_IsPropertySettable,
    QM_GetPropertyDataSize,
    QM_GetPropertyData,
    QM_SetPropertyData,
    QM_StartIO,
    QM_StopIO,
    QM_GetZeroTimeStamp,
    QM_WillDoIOOperation,
    QM_BeginIOOperation,
    QM_DoIOOperation,
    QM_EndIOOperation,
};

static AudioServerPlugInDriverInterface* gInterfacePtr = &gInterface;
static AudioServerPlugInDriverRef gDriverRef = &gInterfacePtr;

__attribute__((visibility("default")))
void* QuacklessMic_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID) {
    (void)inAllocator;
    if (CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) {
        return gDriverRef;
    }
    return NULL;
}

static HRESULT QM_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface) {
    if (inDriver != gDriverRef || outInterface == NULL) {
        return kAudioHardwareBadObjectError;
    }
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    Boolean match = CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(requested);
    if (!match) {
        *outInterface = NULL;
        return E_NOINTERFACE;
    }
    QM_AddRef(inDriver);
    *outInterface = inDriver;
    return S_OK;
}

static ULONG QM_AddRef(void* inDriver) {
    if (inDriver != gDriverRef) return 0;
    pthread_mutex_lock(&gStateLock);
    UInt32 count = ++gRefCount;
    pthread_mutex_unlock(&gStateLock);
    return count;
}

static ULONG QM_Release(void* inDriver) {
    if (inDriver != gDriverRef) return 0;
    pthread_mutex_lock(&gStateLock);
    UInt32 count = gRefCount > 0 ? --gRefCount : 0;
    pthread_mutex_unlock(&gStateLock);
    return count;
}

static OSStatus QM_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost) {
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    gHost = inHost;
    struct mach_timebase_info tb;
    mach_timebase_info(&tb);
    Float64 ticksPerSecond = ((Float64)tb.denom / (Float64)tb.numer) * 1000000000.0;
    gHostTicksPerFrame = ticksPerSecond / SAMPLE_RATE;
    return kAudioHardwareNoError;
}

static OSStatus QM_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription, const AudioServerPlugInClientInfo* inClientInfo, AudioObjectID* outDeviceObjectID) {
    (void)inDriver; (void)inDescription; (void)inClientInfo; (void)outDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus QM_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID) {
    (void)inDriver; (void)inDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus QM_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo* inClientInfo) {
    (void)inDriver; (void)inDeviceObjectID; (void)inClientInfo;
    return kAudioHardwareNoError;
}

static OSStatus QM_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo* inClientInfo) {
    (void)inDriver; (void)inDeviceObjectID; (void)inClientInfo;
    return kAudioHardwareNoError;
}

static OSStatus QM_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void* inChangeInfo) {
    (void)inDriver; (void)inDeviceObjectID; (void)inChangeAction; (void)inChangeInfo;
    return kAudioHardwareNoError;
}

static OSStatus QM_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void* inChangeInfo) {
    (void)inDriver; (void)inDeviceObjectID; (void)inChangeAction; (void)inChangeInfo;
    return kAudioHardwareNoError;
}

static Boolean HasPlugInProperty(const AudioObjectPropertyAddress* a) {
    switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass:
        case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyManufacturer:
        case kAudioObjectPropertyOwnedObjects:
        case kAudioPlugInPropertyDeviceList:
        case kAudioPlugInPropertyTranslateUIDToDevice:
        case kAudioPlugInPropertyResourceBundle:
            return true;
        default:
            return false;
    }
}

static Boolean HasDeviceProperty(AudioObjectID id, const AudioObjectPropertyAddress* a) {
    switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass:
        case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyName:
        case kAudioObjectPropertyManufacturer:
        case kAudioObjectPropertyOwnedObjects:
        case kAudioObjectPropertyControlList:
        case kAudioDevicePropertyDeviceUID:
        case kAudioDevicePropertyModelUID:
        case kAudioDevicePropertyTransportType:
        case kAudioDevicePropertyRelatedDevices:
        case kAudioDevicePropertyClockDomain:
        case kAudioDevicePropertyDeviceIsAlive:
        case kAudioDevicePropertyDeviceIsRunning:
        case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
        case kAudioDevicePropertyLatency:
        case kAudioDevicePropertyStreams:
        case kAudioDevicePropertySafetyOffset:
        case kAudioDevicePropertyNominalSampleRate:
        case kAudioDevicePropertyAvailableNominalSampleRates:
        case kAudioDevicePropertyIsHidden:
        case kAudioDevicePropertyZeroTimeStampPeriod:
        case kAudioDevicePropertyClockIsStable:
            return true;
        case kAudioObjectPropertyCustomPropertyInfoList:
        case kQuacklessMicPropertyExternalMute:
            return IsMic(id);
        case kAudioDevicePropertyPreferredChannelLayout:
            if (IsMic(id)) return a->mScope == kAudioObjectPropertyScopeInput || a->mScope == kAudioObjectPropertyScopeGlobal;
            return a->mScope == kAudioObjectPropertyScopeOutput || a->mScope == kAudioObjectPropertyScopeGlobal;
        default:
            return false;
    }
}

static Boolean HasStreamProperty(const AudioObjectPropertyAddress* a) {
    switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass:
        case kAudioObjectPropertyOwner:
        case kAudioStreamPropertyIsActive:
        case kAudioStreamPropertyDirection:
        case kAudioStreamPropertyTerminalType:
        case kAudioStreamPropertyStartingChannel:
        case kAudioStreamPropertyLatency:
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat:
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyAvailablePhysicalFormats:
            return true;
        default:
            return false;
    }
}

static Boolean QM_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef || inAddress == NULL) return false;
    if (inObjectID == kObjectID_PlugIn) return HasPlugInProperty(inAddress);
    if (IsDevice(inObjectID)) return HasDeviceProperty(inObjectID, inAddress);
    if (IsStream(inObjectID)) return HasStreamProperty(inAddress);
    return false;
}

static OSStatus QM_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, Boolean* outIsSettable) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef || inAddress == NULL || outIsSettable == NULL) return kAudioHardwareBadObjectError;
    if (!QM_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) return kAudioHardwareUnknownPropertyError;
    *outIsSettable = (IsMic(inObjectID) && inAddress->mSelector == kQuacklessMicPropertyExternalMute);
    return kAudioHardwareNoError;
}

static Boolean DeviceHasStreamInScope(AudioObjectID id, AudioObjectPropertyScope scope) {
    if (IsMic(id)) return scope == kAudioObjectPropertyScopeGlobal || scope == kAudioObjectPropertyScopeInput;
    return scope == kAudioObjectPropertyScopeGlobal || scope == kAudioObjectPropertyScopeOutput;
}

static OSStatus QM_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32* outDataSize) {
    (void)inClientProcessID; (void)inQualifierDataSize; (void)inQualifierData;
    if (inDriver != gDriverRef || inAddress == NULL || outDataSize == NULL) return kAudioHardwareBadObjectError;

    if (inObjectID == kObjectID_PlugIn) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:
            case kAudioObjectPropertyClass:
            case kAudioObjectPropertyOwner:
            case kAudioPlugInPropertyTranslateUIDToDevice:
                *outDataSize = sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyManufacturer:
            case kAudioPlugInPropertyResourceBundle:
                *outDataSize = sizeof(CFStringRef);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyOwnedObjects:
            case kAudioPlugInPropertyDeviceList:
                *outDataSize = 2 * sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            default:
                return kAudioHardwareUnknownPropertyError;
        }
    }

    if (IsDevice(inObjectID)) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:
            case kAudioObjectPropertyClass:
            case kAudioObjectPropertyOwner:
            case kAudioDevicePropertyTransportType:
            case kAudioDevicePropertyClockDomain:
            case kAudioDevicePropertyDeviceIsAlive:
            case kAudioDevicePropertyDeviceIsRunning:
            case kAudioDevicePropertyDeviceCanBeDefaultDevice:
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertySafetyOffset:
            case kAudioDevicePropertyIsHidden:
            case kAudioDevicePropertyZeroTimeStampPeriod:
            case kAudioDevicePropertyClockIsStable:
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyName:
            case kAudioObjectPropertyManufacturer:
            case kAudioDevicePropertyDeviceUID:
            case kAudioDevicePropertyModelUID:
                *outDataSize = sizeof(CFStringRef);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyCustomPropertyInfoList:
                if (!IsMic(inObjectID)) return kAudioHardwareUnknownPropertyError;
                *outDataSize = sizeof(AudioServerPlugInCustomPropertyInfo);
                return kAudioHardwareNoError;
            case kQuacklessMicPropertyExternalMute:
                if (!IsMic(inObjectID)) return kAudioHardwareUnknownPropertyError;
                *outDataSize = sizeof(CFPropertyListRef);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyRelatedDevices:
                *outDataSize = sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyOwnedObjects:
            case kAudioDevicePropertyStreams:
                *outDataSize = DeviceHasStreamInScope(inObjectID, inAddress->mScope) ? sizeof(AudioObjectID) : 0;
                return kAudioHardwareNoError;
            case kAudioObjectPropertyControlList:
                *outDataSize = 0;
                return kAudioHardwareNoError;
            case kAudioDevicePropertyNominalSampleRate:
                *outDataSize = sizeof(Float64);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyAvailableNominalSampleRates:
                *outDataSize = sizeof(AudioValueRange);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyPreferredChannelLayout:
                *outDataSize = offsetof(AudioChannelLayout, mChannelDescriptions) + CHANNELS * sizeof(AudioChannelDescription);
                return kAudioHardwareNoError;
            default:
                return kAudioHardwareUnknownPropertyError;
        }
    }

    if (IsStream(inObjectID)) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:
            case kAudioObjectPropertyClass:
            case kAudioObjectPropertyOwner:
            case kAudioStreamPropertyIsActive:
            case kAudioStreamPropertyDirection:
            case kAudioStreamPropertyTerminalType:
            case kAudioStreamPropertyStartingChannel:
            case kAudioStreamPropertyLatency:
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat:
                *outDataSize = sizeof(AudioStreamBasicDescription);
                return kAudioHardwareNoError;
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats:
                *outDataSize = sizeof(AudioStreamRangedDescription);
                return kAudioHardwareNoError;
            default:
                return kAudioHardwareUnknownPropertyError;
        }
    }

    return kAudioHardwareBadObjectError;
}

static OSStatus QM_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32 inDataSize, UInt32* outDataSize, void* outData) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef || inAddress == NULL || outDataSize == NULL || outData == NULL) return kAudioHardwareBadObjectError;

    if (inObjectID == kObjectID_PlugIn) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:
                if (inDataSize < sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
                *(AudioClassID*)outData = kAudioObjectClassID;
                *outDataSize = sizeof(AudioClassID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyClass:
                if (inDataSize < sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
                *(AudioClassID*)outData = kAudioPlugInClassID;
                *outDataSize = sizeof(AudioClassID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyOwner:
                if (inDataSize < sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
                *(AudioObjectID*)outData = kAudioObjectUnknown;
                *outDataSize = sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyManufacturer:
                if (inDataSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
                *(CFStringRef*)outData = MANUFACTURER;
                *outDataSize = sizeof(CFStringRef);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyOwnedObjects:
            case kAudioPlugInPropertyDeviceList: {
                UInt32 count = inDataSize / sizeof(AudioObjectID);
                AudioObjectID devices[2] = { kObjectID_MicDevice, kObjectID_FeedDevice };
                if (count > 2) count = 2;
                memcpy(outData, devices, count * sizeof(AudioObjectID));
                *outDataSize = count * sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            }
            case kAudioPlugInPropertyTranslateUIDToDevice: {
                if (inQualifierDataSize < sizeof(CFStringRef) || inQualifierData == NULL || inDataSize < sizeof(AudioObjectID)) {
                    return kAudioHardwareBadPropertySizeError;
                }
                CFStringRef uid = *(const CFStringRef*)inQualifierData;
                AudioObjectID found = kAudioObjectUnknown;
                if (uid != NULL) {
                    if (CFEqual(uid, MIC_UID)) found = kObjectID_MicDevice;
                    else if (CFEqual(uid, FEED_UID)) found = kObjectID_FeedDevice;
                }
                *(AudioObjectID*)outData = found;
                *outDataSize = sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            }
            case kAudioPlugInPropertyResourceBundle:
                if (inDataSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
                *(CFStringRef*)outData = CFSTR("");
                *outDataSize = sizeof(CFStringRef);
                return kAudioHardwareNoError;
            default:
                return kAudioHardwareUnknownPropertyError;
        }
    }

    if (IsDevice(inObjectID)) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:
                if (inDataSize < sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
                *(AudioClassID*)outData = kAudioObjectClassID;
                *outDataSize = sizeof(AudioClassID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyClass:
                if (inDataSize < sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
                *(AudioClassID*)outData = kAudioDeviceClassID;
                *outDataSize = sizeof(AudioClassID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyOwner:
                if (inDataSize < sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
                *(AudioObjectID*)outData = kObjectID_PlugIn;
                *outDataSize = sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyName:
                if (inDataSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
                *(CFStringRef*)outData = IsMic(inObjectID) ? MIC_NAME : FEED_NAME;
                *outDataSize = sizeof(CFStringRef);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyManufacturer:
                if (inDataSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
                *(CFStringRef*)outData = MANUFACTURER;
                *outDataSize = sizeof(CFStringRef);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyCustomPropertyInfoList: {
                if (!IsMic(inObjectID)) return kAudioHardwareUnknownPropertyError;
                if (inDataSize < sizeof(AudioServerPlugInCustomPropertyInfo)) return kAudioHardwareBadPropertySizeError;
                AudioServerPlugInCustomPropertyInfo info = {
                    kQuacklessMicPropertyExternalMute,
                    kAudioServerPlugInCustomPropertyDataTypeCFPropertyList,
                    kAudioServerPlugInCustomPropertyDataTypeNone,
                };
                *(AudioServerPlugInCustomPropertyInfo*)outData = info;
                *outDataSize = sizeof(AudioServerPlugInCustomPropertyInfo);
                return kAudioHardwareNoError;
            }
            case kQuacklessMicPropertyExternalMute: {
                if (!IsMic(inObjectID)) return kAudioHardwareUnknownPropertyError;
                if (inDataSize < sizeof(CFPropertyListRef)) return kAudioHardwareBadPropertySizeError;
                Boolean muted = atomic_load_explicit(&gExternalMute, memory_order_acquire) != 0;
                CFBooleanRef value = muted ? kCFBooleanTrue : kCFBooleanFalse;
                CFRetain(value);
                *(CFPropertyListRef*)outData = value;
                *outDataSize = sizeof(CFPropertyListRef);
                return kAudioHardwareNoError;
            }
            case kAudioDevicePropertyDeviceUID:
                if (inDataSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
                *(CFStringRef*)outData = IsMic(inObjectID) ? MIC_UID : FEED_UID;
                *outDataSize = sizeof(CFStringRef);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyModelUID:
                if (inDataSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
                *(CFStringRef*)outData = MODEL_UID;
                *outDataSize = sizeof(CFStringRef);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyTransportType:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                // Mac Catalyst AVAudioSession (e.g. WhatsApp) hides kAudioDeviceTransportTypeVirtual inputs.
                *(UInt32*)outData = IsMic(inObjectID) ? kAudioDeviceTransportTypeUSB : kAudioDeviceTransportTypeVirtual;
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyRelatedDevices:
                if (inDataSize < sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
                *(AudioObjectID*)outData = inObjectID;
                *outDataSize = sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyClockDomain:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32*)outData = CLOCK_DOMAIN;
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyDeviceIsAlive:
            case kAudioDevicePropertyClockIsStable:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32*)outData = 1;
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyDeviceIsRunning:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                pthread_mutex_lock(&gStateLock);
                *(UInt32*)outData = IsMic(inObjectID) ? (gMicIOClients > 0 ? 1 : 0) : (gFeedIOClients > 0 ? 1 : 0);
                pthread_mutex_unlock(&gStateLock);
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyDeviceCanBeDefaultDevice:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32*)outData = (IsMic(inObjectID) && inAddress->mScope == kAudioObjectPropertyScopeInput) ? 1 : 0;
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertySafetyOffset:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32*)outData = 0;
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyIsHidden:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32*)outData = IsFeed(inObjectID) ? 1 : 0;
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyOwnedObjects:
            case kAudioDevicePropertyStreams:
                if (DeviceHasStreamInScope(inObjectID, inAddress->mScope) && inDataSize >= sizeof(AudioObjectID)) {
                    *(AudioObjectID*)outData = IsMic(inObjectID) ? kObjectID_MicInputStream : kObjectID_FeedOutputStream;
                    *outDataSize = sizeof(AudioObjectID);
                } else {
                    *outDataSize = 0;
                }
                return kAudioHardwareNoError;
            case kAudioObjectPropertyControlList:
                *outDataSize = 0;
                return kAudioHardwareNoError;
            case kAudioDevicePropertyNominalSampleRate:
                if (inDataSize < sizeof(Float64)) return kAudioHardwareBadPropertySizeError;
                *(Float64*)outData = SAMPLE_RATE;
                *outDataSize = sizeof(Float64);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyAvailableNominalSampleRates:
                if (inDataSize < sizeof(AudioValueRange)) return kAudioHardwareBadPropertySizeError;
                ((AudioValueRange*)outData)->mMinimum = SAMPLE_RATE;
                ((AudioValueRange*)outData)->mMaximum = SAMPLE_RATE;
                *outDataSize = sizeof(AudioValueRange);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyPreferredChannelLayout: {
                UInt32 needed = offsetof(AudioChannelLayout, mChannelDescriptions) + CHANNELS * sizeof(AudioChannelDescription);
                if (inDataSize < needed) return kAudioHardwareBadPropertySizeError;
                AudioChannelLayout* layout = (AudioChannelLayout*)outData;
                memset(layout, 0, needed);
                layout->mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions;
                layout->mNumberChannelDescriptions = CHANNELS;
                layout->mChannelDescriptions[0].mChannelLabel = kAudioChannelLabel_Mono;
                *outDataSize = needed;
                return kAudioHardwareNoError;
            }
            case kAudioDevicePropertyZeroTimeStampPeriod:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32*)outData = ZERO_TS_PERIOD;
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            default:
                return kAudioHardwareUnknownPropertyError;
        }
    }

    if (IsStream(inObjectID)) {
        Boolean isInput = (inObjectID == kObjectID_MicInputStream);
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:
                if (inDataSize < sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
                *(AudioClassID*)outData = kAudioObjectClassID;
                *outDataSize = sizeof(AudioClassID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyClass:
                if (inDataSize < sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
                *(AudioClassID*)outData = kAudioStreamClassID;
                *outDataSize = sizeof(AudioClassID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyOwner:
                if (inDataSize < sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
                *(AudioObjectID*)outData = isInput ? kObjectID_MicDevice : kObjectID_FeedDevice;
                *outDataSize = sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            case kAudioStreamPropertyIsActive:
            case kAudioStreamPropertyStartingChannel:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32*)outData = 1;
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioStreamPropertyDirection:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32*)outData = isInput ? 1 : 0;
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioStreamPropertyTerminalType:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32*)outData = isInput ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeLine;
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioStreamPropertyLatency:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32*)outData = 0;
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat:
                if (inDataSize < sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
                *(AudioStreamBasicDescription*)outData = MakeFormat();
                *outDataSize = sizeof(AudioStreamBasicDescription);
                return kAudioHardwareNoError;
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats:
                if (inDataSize < sizeof(AudioStreamRangedDescription)) return kAudioHardwareBadPropertySizeError;
                *(AudioStreamRangedDescription*)outData = MakeRangedFormat();
                *outDataSize = sizeof(AudioStreamRangedDescription);
                return kAudioHardwareNoError;
            default:
                return kAudioHardwareUnknownPropertyError;
        }
    }

    return kAudioHardwareBadObjectError;
}

static OSStatus QM_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32 inDataSize, const void* inData) {
    (void)inClientProcessID; (void)inQualifierDataSize; (void)inQualifierData;
    if (inDriver != gDriverRef || inAddress == NULL || inData == NULL) return kAudioHardwareBadObjectError;
    if (IsMic(inObjectID) && inAddress->mSelector == kQuacklessMicPropertyExternalMute) {
        if (inDataSize < sizeof(CFPropertyListRef)) return kAudioHardwareBadPropertySizeError;
        CFPropertyListRef value = *(const CFPropertyListRef*)inData;
        uint32_t muted = 0;
        if (value != NULL && CFGetTypeID(value) == CFBooleanGetTypeID()) {
            muted = CFBooleanGetValue((CFBooleanRef)value) ? 1 : 0;
        } else if (value != NULL && CFGetTypeID(value) == CFNumberGetTypeID()) {
            int num = 0;
            CFNumberGetValue((CFNumberRef)value, kCFNumberIntType, &num);
            muted = num != 0 ? 1 : 0;
        }
        atomic_store_explicit(&gExternalMute, muted, memory_order_release);
        return kAudioHardwareNoError;
    }
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus QM_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef || !IsDevice(inDeviceObjectID)) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gStateLock);
    if (IsMic(inDeviceObjectID)) {
        if (gMicIOClients == 0) {
            gMicAnchorHost = mach_absolute_time();
            gMicSeed++;
            gMuteGain = atomic_load_explicit(&gExternalMute, memory_order_acquire) ? 0.0f : 1.0f;
            atomic_store_explicit(&gPrimed, 0, memory_order_release);
        }
        gMicIOClients++;
    } else {
        if (gFeedIOClients == 0) {
            memset(gRing, 0, sizeof(gRing));
            atomic_store_explicit(&gWriteIndex, 0, memory_order_relaxed);
            atomic_store_explicit(&gReadIndex, 0, memory_order_relaxed);
            atomic_store_explicit(&gPrimed, 0, memory_order_relaxed);
            gFeedAnchorHost = mach_absolute_time();
            gFeedSeed++;
            atomic_store_explicit(&gFeedRunning, 1, memory_order_release);
        }
        gFeedIOClients++;
    }
    pthread_mutex_unlock(&gStateLock);
    return kAudioHardwareNoError;
}

static OSStatus QM_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef || !IsDevice(inDeviceObjectID)) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gStateLock);
    if (IsMic(inDeviceObjectID)) {
        if (gMicIOClients > 0) gMicIOClients--;
    } else {
        if (gFeedIOClients > 0) gFeedIOClients--;
        if (gFeedIOClients == 0) {
            atomic_store_explicit(&gFeedRunning, 0, memory_order_release);
            atomic_store_explicit(&gPrimed, 0, memory_order_release);
        }
    }
    pthread_mutex_unlock(&gStateLock);
    return kAudioHardwareNoError;
}

static OSStatus QM_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, Float64* outSampleTime, UInt64* outHostTime, UInt64* outSeed) {
    (void)inClientID;
    if (inDriver != gDriverRef || !IsDevice(inDeviceObjectID)) return kAudioHardwareBadObjectError;
    UInt64 anchor = IsMic(inDeviceObjectID) ? gMicAnchorHost : gFeedAnchorHost;
    UInt64 seed = IsMic(inDeviceObjectID) ? gMicSeed : gFeedSeed;
    UInt64 now = mach_absolute_time();
    Float64 periodTicks = gHostTicksPerFrame * (Float64)ZERO_TS_PERIOD;
    UInt64 periods = (now > anchor && periodTicks > 0.0) ? (UInt64)((Float64)(now - anchor) / periodTicks) : 0;
    *outSampleTime = (Float64)(periods * (UInt64)ZERO_TS_PERIOD);
    *outHostTime = anchor + (UInt64)((Float64)periods * periodTicks);
    *outSeed = seed;
    return kAudioHardwareNoError;
}

static OSStatus QM_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, Boolean* outWillDo, Boolean* outWillDoInPlace) {
    (void)inClientID;
    if (inDriver != gDriverRef || !IsDevice(inDeviceObjectID)) return kAudioHardwareBadObjectError;
    Boolean willDo = false;
    if (IsMic(inDeviceObjectID) && inOperationID == kAudioServerPlugInIOOperationReadInput) willDo = true;
    if (IsFeed(inDeviceObjectID) && inOperationID == kAudioServerPlugInIOOperationWriteMix) willDo = true;
    if (outWillDo) *outWillDo = willDo;
    if (outWillDoInPlace) *outWillDoInPlace = willDo;
    return kAudioHardwareNoError;
}

static OSStatus QM_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo) {
    (void)inDriver; (void)inDeviceObjectID; (void)inClientID; (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    return kAudioHardwareNoError;
}

static OSStatus QM_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo, void* ioMainBuffer, void* ioSecondaryBuffer) {
    (void)inStreamObjectID; (void)inClientID; (void)inIOCycleInfo; (void)ioSecondaryBuffer;
    if (inDriver != gDriverRef || ioMainBuffer == NULL) return kAudioHardwareBadObjectError;

    if (IsFeed(inDeviceObjectID) && inOperationID == kAudioServerPlugInIOOperationWriteMix) {
        const Float32* src = (const Float32*)ioMainBuffer;
        uint64_t w = atomic_load_explicit(&gWriteIndex, memory_order_relaxed);
        UInt32 remaining = inIOBufferFrameSize;
        UInt32 offset = 0;
        while (remaining > 0) {
            UInt32 pos = (UInt32)(w & RING_MASK);
            UInt32 chunk = RING_FRAMES - pos;
            if (chunk > remaining) chunk = remaining;
            memcpy(&gRing[pos * CHANNELS], &src[offset * CHANNELS], chunk * CHANNELS * sizeof(Float32));
            w += chunk;
            offset += chunk;
            remaining -= chunk;
        }
        atomic_store_explicit(&gWriteIndex, w, memory_order_release);
        return kAudioHardwareNoError;
    }

    if (IsMic(inDeviceObjectID) && inOperationID == kAudioServerPlugInIOOperationReadInput) {
        Float32* dst = (Float32*)ioMainBuffer;
        size_t totalBytes = (size_t)inIOBufferFrameSize * CHANNELS * sizeof(Float32);
        if (!atomic_load_explicit(&gFeedRunning, memory_order_acquire)) {
            memset(dst, 0, totalBytes);
            return kAudioHardwareNoError;
        }
        uint64_t w = atomic_load_explicit(&gWriteIndex, memory_order_acquire);
        uint64_t r = atomic_load_explicit(&gReadIndex, memory_order_relaxed);
        uint64_t targetLag = inIOBufferFrameSize > TARGET_LAG_FRAMES ? inIOBufferFrameSize : TARGET_LAG_FRAMES;
        uint64_t maxLag = targetLag * 3;
        if (maxLag < MAX_LAG_FRAMES) maxLag = MAX_LAG_FRAMES;
        if (!atomic_load_explicit(&gPrimed, memory_order_acquire)) {
            if (w < targetLag + inIOBufferFrameSize) {
                memset(dst, 0, totalBytes);
                return kAudioHardwareNoError;
            }
            r = w - targetLag;
            atomic_store_explicit(&gPrimed, 1, memory_order_release);
        }
        if (r > w) {
            r = w;
        }
        uint64_t available = w - r;
        if (available > maxLag) {
            r = w - targetLag;
            available = targetLag;
        }
        if (available < inIOBufferFrameSize) {
            // Re-prime cleanly rather than emitting repeated partial-frame chops.
            atomic_store_explicit(&gPrimed, 0, memory_order_release);
            memset(dst, 0, totalBytes);
            return kAudioHardwareNoError;
        }

        UInt32 remaining = inIOBufferFrameSize;
        UInt32 offset = 0;
        while (remaining > 0) {
            UInt32 pos = (UInt32)(r & RING_MASK);
            UInt32 chunk = RING_FRAMES - pos;
            if (chunk > remaining) chunk = remaining;
            memcpy(&dst[offset * CHANNELS], &gRing[pos * CHANNELS], chunk * CHANNELS * sizeof(Float32));
            r += chunk;
            offset += chunk;
            remaining -= chunk;
        }
        atomic_store_explicit(&gReadIndex, r, memory_order_relaxed);

        Boolean muted = atomic_load_explicit(&gExternalMute, memory_order_acquire) != 0;
        Float32 level = gMuteGain;
        if (muted && level <= 0.0f) {
            memset(dst, 0, totalBytes);
        } else if (muted || level < 1.0f) {
            for (UInt32 frame = 0; frame < inIOBufferFrameSize; frame++) {
                if (muted) {
                    level -= RAMP_STEP;
                    if (level < 0.0f) level = 0.0f;
                } else {
                    level += RAMP_STEP;
                    if (level > 1.0f) level = 1.0f;
                }
                dst[frame] *= level;
            }
            gMuteGain = level;
        }
        return kAudioHardwareNoError;
    }

    return kAudioHardwareNoError;
}

static OSStatus QM_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo) {
    (void)inDriver; (void)inDeviceObjectID; (void)inClientID; (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    return kAudioHardwareNoError;
}
