#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <cassert>
#include <cstdio>
#include <cstring>
int main(int argc,char** argv) {
    assert(argc==2);
    auto path=CFURLCreateFromFileSystemRepresentation(nullptr,(const UInt8*)argv[1],strlen(argv[1]),true);
    assert(path);
    auto plug=CFPlugInCreate(nullptr,path);
    assert(plug);
    auto ids=CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID,plug);
    assert(ids && CFArrayGetCount(ids)==1);
    auto factory=(CFUUIDRef)CFArrayGetValueAtIndex(ids,0);
    auto instance=(AudioServerPlugInDriverRef)CFPlugInInstanceCreate(nullptr,factory,kAudioServerPlugInTypeUUID);
    assert(instance && *instance);
    void *iface=nullptr;
    auto hr=(*instance)->QueryInterface(instance,CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID),&iface);
    assert(hr==S_OK && iface==instance);
    (*instance)->Release(instance);
    CFRelease(ids);CFRelease(plug);CFRelease(path);
    puts("PASS packaged Core Audio factory loads and exposes the expected interface");
}
