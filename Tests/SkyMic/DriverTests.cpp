// Local AudioServerPlugIn host. No registration, mic, Bluetooth, or system preferences.
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <cassert>
#include <cstdio>
#include <vector>
#include <unistd.h>
#include <dlfcn.h>
#include <cstring>

static AudioServerPlugInDriverRef driver;
static constexpr UInt32 plugin = kAudioObjectPlugInObject, packet = 'fgp1';
static constexpr UInt32 input = kAudioObjectPropertyScopeInput, output = kAudioObjectPropertyScopeOutput;
static constexpr UInt32 global = kAudioObjectPropertyScopeGlobal;
static UInt32 size(UInt32 object, UInt32 key, UInt32 scope=global) {
    AudioObjectPropertyAddress a{key,scope,0};
    UInt32 n = 0;
    assert((*driver)->GetPropertyDataSize(driver,object,getpid(),&a,0,nullptr,&n)==0);
    return n;
}
template<typename T> T get(UInt32 object, UInt32 key, UInt32 scope=global) {
    AudioObjectPropertyAddress a{key,scope,0};
    T value{};
    UInt32 n=0;
    assert((*driver)->HasProperty(driver,object,getpid(),&a));
    assert(size(object,key,scope)==sizeof(T));
    assert((*driver)->GetPropertyData(driver,object,getpid(),&a,0,nullptr,sizeof(T),&n,&value)==0);
    assert(n==sizeof(T));
    return value;
}
static OSStatus send(UInt64 command, UInt64 token=123, unsigned samples=0, int pid=getpid()) {
    std::vector<UInt8> bytes(16+samples*sizeof(float));
    memcpy(bytes.data(),&token,8); memcpy(bytes.data()+8,&command,8);
    for(unsigned i=0;i<samples;i++){
        float f=i%2 ? .2f : -.2f;
        memcpy(bytes.data()+16+i*4,&f,4);
    }
    auto data=CFDataCreate(nullptr,bytes.data(),bytes.size());
    AudioObjectPropertyAddress a{packet,global,0};
    auto e=(*driver)->SetPropertyData(driver,plugin,pid,&a,0,nullptr,sizeof(data),&data);
    CFRelease(data);
    return e;
}
int main(int argc,char **argv) {
    assert(argc==2);
    void *lib=dlopen(argv[1],RTLD_NOW | RTLD_LOCAL);
    if(!lib){fprintf(stderr,"%s\n",dlerror());return 1;}
    auto make=(void*(*)(CFAllocatorRef,CFUUIDRef))dlsym(lib,"FeiguFactory");
    assert(make);
    driver=(AudioServerPlugInDriverRef)make(nullptr,kAudioServerPlugInTypeUUID);
    assert(driver);
    AudioServerPlugInHostInterface host{};
    host.PropertiesChanged=[](AudioServerPlugInHostRef, AudioObjectID, UInt32,const AudioObjectPropertyAddress*)->OSStatus {return noErr;};
    assert(!(*driver)->Initialize(driver,&host));
    assert(size(plugin,kAudioPlugInPropertyDeviceList)==0);
    assert(!send(1));
    auto dev=get<UInt32>(plugin,kAudioPlugInPropertyDeviceList);
    assert(get<UInt32>(dev,kAudioDevicePropertyDeviceCanBeDefaultDevice,input)==1);
    assert(get<UInt32>(dev,kAudioDevicePropertyDeviceCanBeDefaultDevice,output)==0);
    assert(!size(dev,kAudioDevicePropertyStreams,output));
    auto stream=get<UInt32>(dev,kAudioDevicePropertyStreams,input);
    assert(get<UInt32>(stream,kAudioStreamPropertyDirection)==1);
    auto fmt=get<AudioStreamBasicDescription>(stream,kAudioStreamPropertyVirtualFormat);
    assert(fmt.mChannelsPerFrame==1 && fmt.mSampleRate==16000 && fmt.mBytesPerFrame==4);
    puts("PASS input-only microphone reports default-input eligibility");
    assert(send(1,456)!=0 && send(4,456,320)!=0 && send(3,123,0,getpid()+1)!=0);
    assert(send(4,123,1300)!=0 && send(4,123,0)!=0);
    puts("PASS competing sessions and malformed audio are rejected");
    assert(!(*driver)->StartIO(driver,dev,1));
    AudioServerPlugInIOCycleInfo cycle{};
    auto receive=[&](bool voiced){
        float data[320];
        std::fill_n(data,320,1.f);
        assert(!(*driver)->DoIOOperation(driver,dev,stream,1,kAudioServerPlugInIOOperationReadInput,320,&cycle,data,nullptr));
        for(unsigned i=0;i<320;i++)assert(data[i]==(voiced?(i%2?.2f:-.2f):0));
    };
    receive(false);
    for(int i=0;i<2;i++){
        assert(!send(4,123,320)); receive(true);
        assert(!send(4,123,320)); assert(!send(5)); receive(false);
    }
    puts("PASS two synthetic black-key holds followed by immediate silence");
    assert(!send(4,123,320)); usleep(300000); receive(false);
    assert(!(*driver)->StopIO(driver,dev,1));
    assert(!send(3));
    assert(size(plugin,kAudioPlugInPropertyDeviceList)==0);
    assert(send(4,123,320)!=0);
    puts("PASS stalled sender drops audio and exit withdraws device");
    assert(!send(1,456)); usleep(4300000);
    assert(!size(plugin,kAudioPlugInPropertyDeviceList));
    puts("PASS microphone withdrawn after lost heartbeat");
}
