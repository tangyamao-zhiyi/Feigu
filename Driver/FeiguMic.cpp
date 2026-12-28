// A single, session-scoped, input-only Core Audio device. No physical devices,
// output mix, network, filesystem, or client HAL calls inside the plug-in.
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <mutex>

namespace {
using ID = AudioObjectID;
using Driver = AudioServerPlugInDriverRef;
using Address = AudioObjectPropertyAddress;
constexpr ID plugin=kAudioObjectPlugInObject, device=2, stream=3;
constexpr UInt32 packetKey='fgp1', period=256, rate=16000;
constexpr UInt32 input=kAudioObjectPropertyScopeInput;
constexpr UInt32 global=kAudioObjectPropertyScopeGlobal;
constexpr OSStatus bad=kAudioHardwareIllegalOperationError, unknown=kAudioHardwareUnknownPropertyError;
constexpr OSStatus small=kAudioHardwareBadPropertySizeError;
#define BUNDLE CFSTR("local.aivoiceremote.FeiguMic")
#define MIC_UID CFSTR("local.aivoiceremote.FeiguMic.input.v1")
#define MIC_NAME CFSTR("飞咕 · 遥控器麦克风")
AudioServerPlugInHostRef host;
std::atomic<UInt32> refs{1}, clients{0};
std::atomic<bool> visible{false}, active{true};
std::mutex control;
UInt64 token=0, heartbeat=0;
pid_t owner=0;
double ticksPerSec;
UInt64 clockOrigin;
dispatch_source_t watchdog;
const AudioStreamBasicDescription format{
    rate,kAudioFormatLinearPCM,kAudioFormatFlagsNativeFloatPacked,4,1,4,1,32,0
};
const AudioServerPlugInCustomPropertyInfo packetInfo{
    packetKey,kAudioServerPlugInCustomPropertyDataTypeCFPropertyList,kAudioServerPlugInCustomPropertyDataTypeNone
};

// Control calls may block on the writer. The real-time thread never waits.
struct AudioQueue {
    static constexpr unsigned capacity=1600;
    std::atomic_flag lock=ATOMIC_FLAG_INIT;
    float samples[capacity]{};
    unsigned head=0,count=0;
    UInt64 last=0;
    void clear() {
        head=count=0;
        last=0;
        std::fill_n(samples,capacity,0.f);
    }
    void push(const UInt8 *src,unsigned frames,UInt64 now){
        while(lock.test_and_set(std::memory_order_acquire)) {}
        if(!frames || now-last > ticksPerSec*0.12) clear();
        for(unsigned i=0;i<frames;i++){
            float sample;
            memcpy(&sample,src+i*4,4);
            samples[(head+count)%capacity]=std::isfinite(sample)?std::clamp(sample,-1.f,1.f):0.f;
            if(count<capacity) ++count;
            else head=(head+1)%capacity;
        }
        last=now;
        lock.clear(std::memory_order_release);
    }
    void read(float *out,UInt32 frames) {
        std::fill_n(out,frames,0.f);
        if(lock.test_and_set(std::memory_order_acquire))return;
        if(!visible.load() || !active.load() || mach_absolute_time()-last > ticksPerSec*0.12) clear();
        const auto n=std::min(frames,count);
        for(unsigned i=0;i<n;i++){
            out[i]=samples[head]; samples[head]=0;
            head=(head+1)%capacity;
        }
        count-=n;
        lock.clear(std::memory_order_release);
    }
} fifo;

void notifyList(){
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{
        const Address updates[]={{kAudioPlugInPropertyDeviceList,global,0},{kAudioObjectPropertyOwnedObjects,global,0}};
        host->PropertiesChanged(host,plugin,2,updates);
    });
}
void withdraw(){
    visible=false;
    token=heartbeat=0;
    owner=0;
    fifo.push(nullptr,0,0);
    notifyList();
}
OSStatus initialize(Driver,AudioServerPlugInHostRef info) {
    if(!info)return bad;
    if(host)return noErr;
    host=info;
    mach_timebase_info_data_t timebase{};
    mach_timebase_info(&timebase);
    ticksPerSec=1e9*timebase.denom/timebase.numer;
    clockOrigin=mach_absolute_time();
    watchdog=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_global_queue(QOS_CLASS_DEFAULT,0));
    if(!watchdog)return bad;
    dispatch_source_set_timer(watchdog,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC/2),NSEC_PER_SEC/2,NSEC_PER_MSEC*25);
    dispatch_source_set_event_handler(watchdog,^{
        std::lock_guard<std::mutex> guard(control);
        if(visible && mach_absolute_time()-heartbeat>3*ticksPerSec) withdraw();
    });
    dispatch_resume(watchdog);
    return noErr;
}

// fgp1 is a CFData property: LE UInt64 session, LE UInt64 operation, Float32 mono PCM.
// Read-back never exposes the session, sender, or audio. Accept only one live writer.
OSStatus accept(pid_t pid, CFTypeRef value) {
    if(!value || CFGetTypeID(value)!=CFDataGetTypeID())return bad;
    auto data=static_cast<CFDataRef>(value);
    auto length=CFDataGetLength(data);
    if(length<16 || length>16+640*4 || length%4!=0)return small;
    const auto *p=CFDataGetBytePtr(data);
    UInt64 key, op;
    memcpy(&key,p,8); memcpy(&op,p+8,8);
    if(!key || op<1 || op>5 || (op==4)!=(length>16))return bad;
    std::lock_guard<std::mutex> guard(control);
    if(op==1){
        if(visible)return bad;
        token=key;
        owner=pid;
        heartbeat=mach_absolute_time();
        fifo.push(nullptr,0,0);
        active=true;
        visible=true;
        notifyList();
        return noErr;
    }
    if(!visible || token!=key || pid!=owner)return bad;
    heartbeat=mach_absolute_time();
    switch(op){
        case 3: withdraw();break;
        case 4: if(active && clients)fifo.push(p+16,UInt32((length-16)/4),heartbeat);break;
        case 5: fifo.push(nullptr,0,0);break;
    }
    return noErr;
}

struct Reader {
    UInt32 capacity;
    UInt32 *length;
    void *dest;
    OSStatus bytes(const void* data, UInt32 n) const {
        if(dest && capacity<n) return small;
        if(dest && n)memcpy(dest,data,n);
        *length=n; return noErr;
    }
    template<typename T> OSStatus put(const T &v)const{return bytes(&v,sizeof(T));}
    OSStatus number(UInt32 n)const{return put(n);}
    OSStatus text(CFStringRef s)const{
        auto result=put(s);
        if(dest && !result)CFRetain(s);
        return result;
    }
    OSStatus none()const{return bytes(nullptr,0);}
};
OSStatus read(ID id, const Address &a, Reader r, UInt32 qsize=0,const void *qualifier=nullptr) {
    if(id!=plugin && id!=device && id!=stream)return kAudioHardwareBadObjectError;
    const bool in=a.mScope==input || a.mScope==global;
    const auto k=a.mSelector;
    switch(k){
        case kAudioObjectPropertyBaseClass:return r.number(kAudioObjectClassID);
        case kAudioObjectPropertyClass:return r.number(id==plugin?kAudioPlugInClassID:id==device?kAudioDeviceClassID:kAudioStreamClassID);
        case kAudioObjectPropertyOwner:return r.number(id==plugin?kAudioObjectUnknown:id==device?plugin:device);
        case kAudioObjectPropertyManufacturer:return r.text(CFSTR("飞咕"));
        case kAudioObjectPropertyName:return r.text(MIC_NAME);
        case kAudioObjectPropertyOwnedObjects:
            if(id==plugin && visible)return r.number(device);
            if(id==device && in)return r.number(stream);
            return r.none();
        case kAudioObjectPropertyCustomPropertyInfoList:return id==plugin?r.put(packetInfo):r.none();
    }
    if(id==plugin){
        switch(k){
            case kAudioPlugInPropertyBundleID:return r.text(BUNDLE);
            case kAudioPlugInPropertyResourceBundle:return r.text(CFSTR(""));
            case kAudioPlugInPropertyDeviceList:return visible?r.number(device):r.none();
            case kAudioPlugInPropertyBoxList:
            case kAudioPlugInPropertyClockDeviceList:return r.none();
            case kAudioPlugInPropertyTranslateUIDToDevice:{
                auto uid=qualifier && qsize==sizeof(CFStringRef)?*static_cast<CFStringRef const*>(qualifier):nullptr;
                return r.number(visible && uid && CFEqual(uid,MIC_UID)?device:kAudioObjectUnknown);
            }
            case packetKey:{
                CFDataRef result=r.dest?CFDataCreate(nullptr,nullptr,0):nullptr;
                auto status=r.put(result);
                if(status && result)CFRelease(result);
                return status;
            }
        }
    }else if(id==device){
        switch(k){
            case kAudioDevicePropertyDeviceUID:return r.text(MIC_UID);
            case kAudioDevicePropertyModelUID:return r.text(BUNDLE);
            case kAudioDevicePropertyTransportType:return r.number(kAudioDeviceTransportTypeVirtual);
            case kAudioDevicePropertyRelatedDevices:return r.number(device);
            case kAudioDevicePropertyDeviceIsAlive:return r.number(visible);
            case kAudioDevicePropertyDeviceIsRunning:return r.number(clients!=0);
            case kAudioDevicePropertyDeviceCanBeDefaultDevice:return r.number(a.mScope==input);
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            case kAudioDevicePropertyIsHidden:
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertyClockDomain:
            case kAudioDevicePropertySafetyOffset:return r.number(0);
            case kAudioDevicePropertyStreams:return in?r.number(stream):r.none();
            case kAudioObjectPropertyControlList:return r.none();
            case kAudioDevicePropertyNominalSampleRate:return r.put(Float64(rate));
            case kAudioDevicePropertyAvailableNominalSampleRates:return r.put(AudioValueRange{rate,rate});
            case kAudioDevicePropertyZeroTimeStampPeriod:return r.number(period);
            case kAudioDevicePropertyClockAlgorithm:return r.number(kAudioDeviceClockAlgorithmRaw);
            case kAudioDevicePropertyClockIsStable:return r.number(1);
        }
    }else{
        switch(k){
            case kAudioStreamPropertyIsActive:return r.number(active);
            case kAudioStreamPropertyDirection:
            case kAudioStreamPropertyStartingChannel:return r.number(1);
            case kAudioStreamPropertyTerminalType:return r.number(kAudioStreamTerminalTypeMicrophone);
            case kAudioStreamPropertyLatency:return r.number(0);
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat:return r.put(format);
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats:return r.put(AudioStreamRangedDescription{format,{rate,rate}});
        }
    }
    return unknown;
}
Boolean has(Driver,ID id,pid_t,const Address *a){
    UInt32 size=0;
    return a && read(id,*a,{0,&size,nullptr})==noErr;
}
OSStatus writable(Driver drv,ID id,pid_t pid,const Address *a,Boolean *out){
    if(!out || !has(drv,id,pid,a))return unknown;
    *out=(id==plugin && a->mSelector==packetKey) || (id==stream && a->mSelector==kAudioStreamPropertyIsActive);
    return noErr;
}
OSStatus sizeOf(Driver,ID id,pid_t,const Address *a,UInt32 qs,const void *q,UInt32 *n){
    if(!a || !n)return bad;
    return read(id,*a,{0,n,nullptr},qs,q);
}
OSStatus get(Driver,ID id,pid_t,const Address *a,UInt32 qs,const void *q,UInt32 cap,UInt32 *n,void *dst){
    if(!a || !n || (cap && !dst))return bad;
    return read(id,*a,{cap,n,dst},qs,q);
}
OSStatus set(Driver,ID id,pid_t pid,const Address *a,UInt32,const void*,UInt32 n,const void *src){
    if(!a || !src)return bad;
    if(id==plugin && a->mSelector==packetKey){
        if(n!=sizeof(CFTypeRef))return small;
        return accept(pid,*static_cast<CFTypeRef const*>(src));
    }
    if(id==stream && a->mSelector==kAudioStreamPropertyIsActive){
        if(n!=sizeof(UInt32))return small;
        bool enabled=*static_cast<const UInt32*>(src)!=0;
        if(active.exchange(enabled)!=enabled){
            fifo.push(nullptr,0,0);
            host->PropertiesChanged(host,stream,1,a);
        }
        return noErr;
    }
    return unknown;
}
OSStatus start(Driver,ID id,UInt32) {
    if(id!=device || !visible)return bad;
    if(clients.fetch_add(1)==0)fifo.push(nullptr,0,0);
    return noErr;
}
OSStatus stop(Driver,ID id,UInt32){
    if(id!=device)return bad;
    auto count=clients.load();
    while(count && !clients.compare_exchange_weak(count,count-1)){}
    if(count==1)fifo.push(nullptr,0,0);
    return noErr;
}
OSStatus timestamp(Driver,ID id,UInt32,Float64 *sample,UInt64 *at,UInt64 *seed){
    if(id!=device || !at || !sample || !seed)return bad;
    const double interval=ticksPerSec*period/rate;
    const UInt64 steps=UInt64((mach_absolute_time()-clockOrigin)/interval);
    *sample=steps*period;*at=clockOrigin+UInt64(steps*interval);*seed=1;
    return noErr;
}
OSStatus willDo(Driver,ID id,UInt32,UInt32 op,Boolean *yes,Boolean *inPlace){
    if(id!=device || !yes || !inPlace)return bad;
    *yes=op==kAudioServerPlugInIOOperationReadInput;*inPlace=true;return noErr;
}
OSStatus boundary(Driver,ID,UInt32,UInt32,UInt32,const AudioServerPlugInIOCycleInfo*){return noErr;}
OSStatus io(Driver,ID id,ID sid,UInt32,UInt32 op,UInt32 count,const AudioServerPlugInIOCycleInfo*,void *main,void*){
    if(id!=device || sid!=stream || !main || op!=kAudioServerPlugInIOOperationReadInput)return bad;
    fifo.read(static_cast<float*>(main),count);return noErr;
}
HRESULT query(void* self,REFIID iid,LPVOID *out){
    if(!out)return E_POINTER;
    *out=nullptr;
    CFUUIDRef type=CFUUIDCreateFromUUIDBytes(nullptr,iid);
    bool valid=CFEqual(type,IUnknownUUID) || CFEqual(type,kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(type);
    if(!valid)return E_NOINTERFACE;
    ++refs; *out=self; return S_OK;
}
ULONG add(void*){return ++refs;}
ULONG release(void*){
    auto n=refs.load();
    while(n && !refs.compare_exchange_weak(n,n-1)){}
    return n?n-1:0;
}
OSStatus create(Driver,CFDictionaryRef,const AudioServerPlugInClientInfo*,ID*){return kAudioHardwareUnsupportedOperationError;}
OSStatus destroy(Driver,ID){return kAudioHardwareUnsupportedOperationError;}
OSStatus client(Driver,ID id,const AudioServerPlugInClientInfo*){return id==device?noErr:bad;}
OSStatus change(Driver,ID,UInt64,void*){return kAudioHardwareUnsupportedOperationError;}
AudioServerPlugInDriverInterface methods{
    nullptr,query,add,release,initialize,create,destroy,client,client,change,change,
    has,writable,sizeOf,get,set,start,stop,timestamp,willDo,boundary,io,boundary
};
AudioServerPlugInDriverInterface *instance=&methods;
}
extern "C" __attribute__((visibility("default")))
void *FeiguFactory(CFAllocatorRef,CFUUIDRef type){
    return type && CFEqual(type,kAudioServerPlugInTypeUUID) ? &instance : nullptr;
}
