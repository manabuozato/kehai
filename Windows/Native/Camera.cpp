// kehai wo kese: Media Foundation software camera. No CRT, camera access or file IO in Frame Server.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mferror.h>
#include <mfvirtualcamera.h>
#include <ks.h>
#include <ksproxy.h>

#ifdef __MINGW32__
// ABI declarations missing from mingw-w64, matching SDK 10.0.26100 mfidl.h.

struct IMFMediaStream2 : IMFMediaStream {
    STDMETHOD(SetStreamState)(MF_STREAM_STATE)=0;
    STDMETHOD(GetStreamState)(MF_STREAM_STATE*)=0;
};
enum MFSampleAllocatorUsage { MFSampleAllocatorUsage_UsesProvidedAllocator,MFSampleAllocatorUsage_UsesCustomAllocator };
struct IMFSampleAllocatorControl : IUnknown {
    STDMETHOD(SetDefaultAllocator)(DWORD,IUnknown*)=0;
    STDMETHOD(GetAllocatorUsage)(DWORD,DWORD*,MFSampleAllocatorUsage*)=0;
};
#endif
static const GUID streamIID={0xc5bc37d6,0x75c7,0x46a1,{0xa1,0x32,0x81,0xb5,0xf7,0x23,0xc2,0x0f}};
static const GUID allocatorIID={0xda62b958,0x3a38,0x4a97,{0xbd,0x27,0x14,0x9c,0x64,0x0c,0x07,0x71}};
#ifdef KEHAI_MSI
// Keep the machine-wide MSI component separate from the original MSIX probe.
static const GUID cls={0x1de04d6a,0x9812,0x47f1,{0xa0,0x71,0x4f,0xea,0x16,0xc7,0x24,0xf5}};
#else
static const GUID cls={0x55761155,0x8bba,0x4ad6,{0x82,0x63,0x7f,0x83,0x2f,0x5e,0x84,0x13}};
#endif
static const GUID channelKey={0xcba81e73,0x2f52,0x49bb,{0xa4,0xb9,0x30,0x2e,0xf5,0x29,0x29,0x11}};
static const GUID pinCapture={0xfb6c4281,0x0353,0x11d1,{0x90,0x5f,0,0,0xc0,0xcc,0x16,0xba}};
static const GUID streamCategory={0x2939e7b8,0xa62e,0x4579,{0xb6,0x74,0xd4,7,0x3d,0xfa,0xbb,0xba}};
static const GUID streamId={0x11bd5120,0xd124,0x446b,{0x88,0xe6,0x17,6,2,0x57,0xff,0xf9}};
static const GUID sharedKey={0x1cb378e9,0xb279,0x41d4,{0xaf,0x97,0x34,0xa2,0x43,0xe6,0x83,0x20}};
static const GUID colorKey={0x17145fd1,0x1b2b,0x423c,{0x80,1,0x2b,0x68,0x33,0xed,0x35,0x88}};
static const DWORD W=1280,H=720,bytes=W*H*3/2;
static const LONGLONG duration=10000000/30;
#define TRY(v) do{ HRESULT hr_=(v); if(FAILED(hr_))return hr_; }while(0)
#define EXPORT extern "C" HRESULT WINAPI
static LONG objects;
static const GUID ksIID={0x28f54685,0x06fd,0x11d2,{0xb2,0x7a,0,0xa0,0xc9,0x22,0x31,0x96}};
#ifdef __MINGW32__
extern "C" void* memset(void* p,int c,size_t len){
    auto b=(volatile unsigned char*)p;
    for(size_t i=0;i<len;i++)b[i]=(unsigned char)c;
    return p;
}
#endif
static bool eq(REFGUID a,REFGUID b){
    for(unsigned i=0;i<sizeof(GUID);i++)if(((const BYTE*)&a)[i]!=((const BYTE*)&b)[i])return false;
    return true;
}
inline void* operator new(size_t,void* p) noexcept {return p;}
template<class T> struct Ref {
    T* p=nullptr;
    Ref()=default;
    Ref(const Ref&)=delete;
    ~Ref(){if(p)p->Release();}
    T* operator->() const {return p;}
    HRESULT copy(T** out){if(!out)return E_POINTER;*out=p;if(!p)return MF_E_SHUTDOWN;p->AddRef();return S_OK;}
};
struct Lock {
    SRWLOCK* l;
    Lock(SRWLOCK& lock):l(&lock){AcquireSRWLockExclusive(l);}
    ~Lock(){ReleaseSRWLockExclusive(l);}
};
template<class T> T* create(){
    auto p=HeapAlloc(GetProcessHeap(),HEAP_ZERO_MEMORY,sizeof(T));
    if(!p)return nullptr;
    InterlockedIncrement(&objects);
    return new(p) T();
}
#define LIFETIME(T) LONG refs=1; \
    STDMETHODIMP_(ULONG) AddRef() override {return InterlockedIncrement(&refs);} \
    STDMETHODIMP_(ULONG) Release() override {LONG n=InterlockedDecrement(&refs);if(!n){this->~T();HeapFree(GetProcessHeap(),0,this);InterlockedDecrement(&objects);}return n;}
#define EVENTS \
    Ref<IMFMediaEventQueue> events; \
    STDMETHODIMP GetEvent(DWORD f,IMFMediaEvent** e) override {return events->GetEvent(f,e);} \
    STDMETHODIMP BeginGetEvent(IMFAsyncCallback* c,IUnknown* u) override {return events->BeginGetEvent(c,u);} \
    STDMETHODIMP EndGetEvent(IMFAsyncResult* r,IMFMediaEvent** e) override {return events->EndGetEvent(r,e);} \
    STDMETHODIMP QueueEvent(MediaEventType t,REFGUID g,HRESULT h,const PROPVARIANT* v) override {return events->QueueEventParamVar(t,g,h,v);}

// Session-only registration. The GUID is a channel identifier, never a path from the client.
EXPORT StartKehai(const GUID* channel, IMFVirtualCamera** out){
    if(!out||!channel)return E_POINTER;
    *out=nullptr;
    TRY(MFStartup(MF_VERSION));
    Ref<IMFVirtualCamera> cam;
    WCHAR className[39];
    if(!StringFromGUID2(cls,className,39)){MFShutdown();return E_FAIL;}
    HRESULT hr=MFCreateVirtualCamera(MFVirtualCameraType_SoftwareCameraSource,MFVirtualCameraLifetime_Session,
        MFVirtualCameraAccess_CurrentUser,L"kehai wo kese",className,nullptr,0,&cam.p);
    if(SUCCEEDED(hr))hr=cam->SetGUID(channelKey,*channel);
    if(SUCCEEDED(hr))hr=cam->Start(nullptr);
    if(FAILED(hr)){
        if(cam.p){cam->Shutdown();cam.p->Release();cam.p=nullptr;}
        MFShutdown();return hr;
    }
    *out=cam.p;cam.p=nullptr;return S_OK;
}
EXPORT KehaiDeviceId(IMFVirtualCamera* cam, WCHAR** id){
    if(!cam||!id)return E_POINTER;
    *id=nullptr;UINT32 length=0;
    return cam->GetAllocatedString(MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_SYMBOLIC_LINK,id,&length);
}
EXPORT StopKehai(IMFVirtualCamera* cam){
    if(!cam)return E_POINTER;
    HRESULT hr=cam->Stop();cam->Shutdown();cam->Release();MFShutdown();return hr;
}

struct Channel {
    WCHAR name[96]={};
    HANDLE pipe=INVALID_HANDLE_VALUE;
    HANDLE ready=nullptr;
    ~Channel(){close();if(ready)CloseHandle(ready);}
    void close(){if(pipe!=INVALID_HANDLE_VALUE){CloseHandle(pipe);pipe=INVALID_HANDLE_VALUE;}}
    HRESULT init(IMFAttributes* config){
        GUID id;
        TRY(config->GetGUID(channelKey,&id));
        constexpr WCHAR prefix[]=L"\\\\.\\pipe\\kehai-";
        for(int i=0;prefix[i];i++)name[i]=prefix[i];
        if(!StringFromGUID2(id,name+ARRAYSIZE(prefix)-1,39))return E_FAIL;
        ready=CreateEventW(nullptr,TRUE,FALSE,nullptr);
        return ready?S_OK:HRESULT_FROM_WIN32(GetLastError());
    }
    bool receive(BYTE* dst){
        if(pipe==INVALID_HANDLE_VALUE){
            pipe=CreateFileW(name,GENERIC_READ,0,nullptr,OPEN_EXISTING,
                FILE_FLAG_OVERLAPPED|SECURITY_SQOS_PRESENT|SECURITY_ANONYMOUS,nullptr);
            if(pipe==INVALID_HANDLE_VALUE)return false;
        }
        ULONGLONG until=GetTickCount64()+100;
        DWORD read=0;
        while(read<bytes){
            OVERLAPPED op={};op.hEvent=ready;ResetEvent(ready);
            DWORD n=0;
            if(!ReadFile(pipe,dst+read,bytes-read,&n,&op)){
                if(GetLastError()!=ERROR_IO_PENDING){close();return false;}
                auto now=GetTickCount64();
                if(now>=until||WaitForSingleObject(ready,(DWORD)(until-now))!=WAIT_OBJECT_0){
                    CancelIoEx(pipe,&op);GetOverlappedResult(pipe,&op,&n,TRUE);close();return false;
                }
                if(!GetOverlappedResult(pipe,&op,&n,FALSE)){close();return false;}
            }
            if(!n){close();return false;}read+=n;
        }
        return true;
    }
};

struct Source final: IMFMediaSourceEx, IMFSampleAllocatorControl, IMFGetService, IKsControl {
    LIFETIME(Source)
    EVENTS
    SRWLOCK mutex=SRWLOCK_INIT;
    Ref<IMFAttributes> attrs,streamAttrs;
    Ref<IMFPresentationDescriptor> pd;
    Ref<IMFStreamDescriptor> desc;
    DWORD queue=0;
    LONG epoch=0;
    bool closed=false,announced=false;
    MF_STREAM_STATE state=MF_STREAM_STATE_STOPPED;
    Channel channel;
    // One clock for the pipe and the camera. Anchor to the intended deadline,
    // not the time Windows happened to resume the preceding request.
    LONGLONG last=0;
    HANDLE tick=nullptr;
    void pace(){
        LONGLONG now=MFGetSystemTime();
        if(!last || now<last-duration || now>=last+2*duration){last=now;return;}
        last+=duration;
        LARGE_INTEGER due;due.QuadPart=now-last;
        if(due.QuadPart>=0)return;
        if(tick && SetWaitableTimer(tick,&due,0,nullptr,nullptr,FALSE)){
            WaitForSingleObject(tick,60);
        }else Sleep((DWORD)(-due.QuadPart/10000));
    }
    struct Stream final: IMFMediaStream2 {
        Source* parent;
        EVENTS
        STDMETHODIMP_(ULONG) AddRef() override {return parent->AddRef();}
        STDMETHODIMP_(ULONG) Release() override {return parent->Release();}
        STDMETHODIMP QueryInterface(REFIID id,void** out) override {
            if(!out)return E_POINTER;*out=nullptr;
            if(!eq(id,IID_IUnknown)&&!eq(id,IID_IMFMediaEventGenerator)&&!eq(id,IID_IMFMediaStream)&&!eq(id,streamIID))return E_NOINTERFACE;
            *out=static_cast<IMFMediaStream2*>(this);AddRef();return S_OK;
        }
        STDMETHODIMP GetMediaSource(IMFMediaSource** out) override {
            if(!out)return E_POINTER;Lock guard(parent->mutex);
            *out=nullptr;if(parent->closed)return MF_E_SHUTDOWN;
            *out=parent;AddRef();return S_OK;
        }
        STDMETHODIMP GetStreamDescriptor(IMFStreamDescriptor** out) override {return parent->desc.copy(out);}
        STDMETHODIMP RequestSample(IUnknown* token) override {return parent->request(token);}
        STDMETHODIMP GetStreamState(MF_STREAM_STATE* out) override {
            if(!out)return E_POINTER;Lock guard(parent->mutex);if(parent->closed)return MF_E_SHUTDOWN;
            *out=parent->state;return S_OK;
        }
        STDMETHODIMP SetStreamState(MF_STREAM_STATE value) override {
            Lock guard(parent->mutex);if(parent->closed)return MF_E_SHUTDOWN;
            if(value!=MF_STREAM_STATE_RUNNING&&value!=MF_STREAM_STATE_STOPPED&&value!=MF_STREAM_STATE_PAUSED)return E_INVALIDARG;
            if(value!=parent->state){parent->epoch++;parent->state=value;if(value!=MF_STREAM_STATE_RUNNING)parent->channel.close();}
            return S_OK;
        }
    } stream;
    struct Request final: IMFAsyncCallback {
        LIFETIME(Request)
        Source* owner=nullptr;
        LONG generation;
        ~Request(){if(owner)owner->Release();}
        STDMETHODIMP QueryInterface(REFIID id,void** out) override {
            if(!out)return E_POINTER;*out=nullptr;
            if(!eq(id,IID_IUnknown)&&!eq(id,IID_IMFAsyncCallback))return E_NOINTERFACE;
            *out=this;AddRef();return S_OK;
        }
        STDMETHODIMP GetParameters(DWORD*,DWORD*) override {return E_NOTIMPL;}
        STDMETHODIMP Invoke(IMFAsyncResult* result) override {
            HRESULT hr=owner->deliver(generation,result->GetStateNoAddRef());
            if(FAILED(hr))owner->stream.QueueEvent(MEError,GUID_NULL,hr,nullptr);
            return S_OK;
        }
    };
    HRESULT request(IUnknown* token){
        Lock guard(mutex);if(closed)return MF_E_SHUTDOWN;
        if(state!=MF_STREAM_STATE_RUNNING)return MF_E_INVALIDREQUEST;
        auto job=create<Request>();if(!job)return E_OUTOFMEMORY;
        AddRef();job->owner=this;job->generation=epoch;
        HRESULT hr=MFPutWorkItem(queue,job,token);job->Release();return hr;
    }
    HRESULT deliver(LONG version,IUnknown* token){
        Lock guard(mutex);
        if(closed||state!=MF_STREAM_STATE_RUNNING||version!=epoch)return S_OK;
        Ref<IMFSample> sample;Ref<IMFMediaBuffer> buffer;
        TRY(MFCreateSample(&sample.p));TRY(MFCreateMemoryBuffer(bytes,&buffer.p));
        BYTE* frame=nullptr;TRY(buffer->Lock(&frame,nullptr,nullptr));
        pace();
        if(!channel.receive(frame)){
            // Studio-range NV12 white, including any partially received frame.
            for(DWORD i=0;i<bytes;i++)frame[i]=i<W*H?235:128;
        }
        TRY(buffer->Unlock());TRY(buffer->SetCurrentLength(bytes));TRY(sample->AddBuffer(buffer.p));
        auto now=MFGetSystemTime();
        TRY(sample->SetSampleTime(now));TRY(sample->SetSampleDuration(duration));
        if(token)TRY(sample->SetUnknown(MFSampleExtension_Token,token));
        return stream.events->QueueEventParamUnk(MEMediaSample,GUID_NULL,S_OK,sample.p);
    }
    ~Source(){if(tick)CloseHandle(tick);if(queue)MFUnlockWorkQueue(queue);}
    HRESULT init(IMFAttributes* config){
        stream.parent=this;
        TRY(channel.init(config));
        tick=CreateWaitableTimerExW(nullptr,nullptr,CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
            TIMER_MODIFY_STATE|SYNCHRONIZE);
        TRY(MFAllocateSerialWorkQueue(MFASYNC_CALLBACK_QUEUE_MULTITHREADED,&queue));
        TRY(MFCreateEventQueue(&events.p));TRY(MFCreateEventQueue(&stream.events.p));
        TRY(MFCreateAttributes(&attrs.p,8));TRY(config->CopyAllItems(attrs.p));
        TRY(attrs->SetGUID(MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE,MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_GUID));
        TRY(MFCreateAttributes(&streamAttrs.p,4));
        TRY(streamAttrs->SetGUID(streamCategory,pinCapture));TRY(streamAttrs->SetUINT32(streamId,0));
        TRY(streamAttrs->SetUINT32(sharedKey,1));TRY(streamAttrs->SetUINT32(colorKey,1));
        Ref<IMFMediaType> mt;TRY(MFCreateMediaType(&mt.p));
        TRY(mt->SetGUID(MF_MT_MAJOR_TYPE,MFMediaType_Video));TRY(mt->SetGUID(MF_MT_SUBTYPE,MFVideoFormat_NV12));
        TRY(mt->SetUINT64(MF_MT_FRAME_SIZE,((UINT64)W<<32)|H));
        TRY(mt->SetUINT64(MF_MT_FRAME_RATE,(30ULL<<32)|1));
        TRY(mt->SetUINT64(MF_MT_PIXEL_ASPECT_RATIO,(1ULL<<32)|1));
        TRY(mt->SetUINT32(MF_MT_DEFAULT_STRIDE,W));TRY(mt->SetUINT32(MF_MT_SAMPLE_SIZE,bytes));
        TRY(mt->SetUINT32(MF_MT_INTERLACE_MODE,MFVideoInterlace_Progressive));
        TRY(mt->SetUINT32(MF_MT_YUV_MATRIX,MFVideoTransferMatrix_BT601));
        TRY(mt->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE,MFNominalRange_16_235));
        TRY(mt->SetUINT32(MF_MT_ALL_SAMPLES_INDEPENDENT,1));TRY(mt->SetUINT32(MF_MT_FIXED_SIZE_SAMPLES,1));
        TRY(MFCreateStreamDescriptor(0,1,&mt.p,&desc.p));
        TRY(streamAttrs->CopyAllItems(desc.p));
        Ref<IMFMediaTypeHandler> handler;TRY(desc->GetMediaTypeHandler(&handler.p));TRY(handler->SetCurrentMediaType(mt.p));
        TRY(MFCreatePresentationDescriptor(1,&desc.p,&pd.p));return pd->SelectStream(0);
    }
    STDMETHODIMP QueryInterface(REFIID id,void** out) override {
        if(!out)return E_POINTER;*out=nullptr;
        if(eq(id,IID_IUnknown)||eq(id,IID_IMFMediaSource)||eq(id,IID_IMFMediaSourceEx)||eq(id,IID_IMFMediaEventGenerator))*out=static_cast<IMFMediaSourceEx*>(this);
        else if(eq(id,allocatorIID))*out=static_cast<IMFSampleAllocatorControl*>(this);
        else if(eq(id,IID_IMFGetService))*out=static_cast<IMFGetService*>(this);
        else if(eq(id,ksIID))*out=static_cast<IKsControl*>(this);
        else return E_NOINTERFACE;
        AddRef();return S_OK;
    }
    STDMETHODIMP GetCharacteristics(DWORD* f) override {if(!f)return E_POINTER;*f=MFMEDIASOURCE_IS_LIVE;return S_OK;}
    STDMETHODIMP CreatePresentationDescriptor(IMFPresentationDescriptor** out) override {
        Lock guard(mutex);return closed?MF_E_SHUTDOWN:pd->Clone(out);
    }
    STDMETHODIMP Start(IMFPresentationDescriptor* selection,const GUID* format,const PROPVARIANT* pos) override {
        if(!selection||!pos)return E_POINTER;
        if(format&&!eq(*format,GUID_NULL))return MF_E_UNSUPPORTED_TIME_FORMAT;
        BOOL selected=FALSE;Ref<IMFStreamDescriptor> requested;
        TRY(selection->GetStreamDescriptorByIndex(0,&selected,&requested.p));
        DWORD id=0;TRY(requested->GetStreamIdentifier(&id));if(id!=0||!selected)return MF_E_INVALIDSTREAMNUMBER;
        Lock guard(mutex);if(closed)return MF_E_SHUTDOWN;
        epoch++;state=MF_STREAM_STATE_RUNNING;last=0;
        TRY(events->QueueEventParamUnk(announced?MEUpdatedStream:MENewStream,GUID_NULL,S_OK,&stream));
        announced=true;
        PROPVARIANT time={};time.vt=VT_I8;time.hVal.QuadPart=MFGetSystemTime();
        TRY(stream.QueueEvent(MEStreamStarted,GUID_NULL,S_OK,&time));
        return QueueEvent(MESourceStarted,GUID_NULL,S_OK,&time);
    }
    STDMETHODIMP Stop() override {
        Lock guard(mutex);if(closed)return MF_E_SHUTDOWN;
        state=MF_STREAM_STATE_STOPPED;epoch++;channel.close();
        TRY(stream.QueueEvent(MEStreamStopped,GUID_NULL,S_OK,nullptr));
        return QueueEvent(MESourceStopped,GUID_NULL,S_OK,nullptr);
    }
    STDMETHODIMP Pause() override {return MF_E_INVALID_STATE_TRANSITION;}
    STDMETHODIMP Shutdown() override {
        {Lock guard(mutex);if(closed)return S_OK;closed=true;epoch++;channel.close();}
        stream.events->Shutdown();return events->Shutdown();
    }
    STDMETHODIMP GetSourceAttributes(IMFAttributes** out) override {return attrs.copy(out);}
    STDMETHODIMP GetStreamAttributes(DWORD id,IMFAttributes** out) override {return id?MF_E_INVALIDSTREAMNUMBER:streamAttrs.copy(out);}
    STDMETHODIMP SetD3DManager(IUnknown*) override {return S_OK;}
    STDMETHODIMP SetDefaultAllocator(DWORD id,IUnknown*) override {return id?MF_E_INVALIDSTREAMNUMBER:S_OK;}
    STDMETHODIMP GetAllocatorUsage(DWORD id,DWORD* input,MFSampleAllocatorUsage* usage) override {
        if(!input||!usage)return E_POINTER;if(id)return MF_E_INVALIDSTREAMNUMBER;
        *input=0;*usage=MFSampleAllocatorUsage_UsesCustomAllocator;return S_OK;
    }
    STDMETHODIMP GetService(REFGUID,REFIID,void** out) override {if(out)*out=nullptr;return MF_E_UNSUPPORTED_SERVICE;}
    STDMETHODIMP KsProperty(PKSPROPERTY,ULONG,LPVOID,ULONG,ULONG*) override {return HRESULT_FROM_WIN32(ERROR_SET_NOT_FOUND);}
    STDMETHODIMP KsMethod(PKSMETHOD,ULONG,LPVOID,ULONG,ULONG*) override {return HRESULT_FROM_WIN32(ERROR_SET_NOT_FOUND);}
    STDMETHODIMP KsEvent(PKSEVENT,ULONG,LPVOID,ULONG,ULONG*) override {return HRESULT_FROM_WIN32(ERROR_SET_NOT_FOUND);}
};
struct Activation final: IMFActivate {
    LIFETIME(Activation)
    Ref<IMFAttributes> attrs;
    Ref<IMFMediaSource> source;
    SRWLOCK mutex=SRWLOCK_INIT;
    STDMETHODIMP QueryInterface(REFIID id,void** out) override {
        if(!out)return E_POINTER;*out=nullptr;
        if(!eq(id,IID_IUnknown)&&!eq(id,IID_IMFActivate)&&!eq(id,IID_IMFAttributes))return E_NOINTERFACE;
        *out=this;AddRef();return S_OK;
    }
    STDMETHODIMP ActivateObject(REFIID id,void** out) override {
        if(!out)return E_POINTER;*out=nullptr;Lock guard(mutex);
        if(!source.p){
            auto s=create<Source>();if(!s)return E_OUTOFMEMORY;
            HRESULT hr=s->init(attrs.p);
            if(FAILED(hr)){s->Release();return hr;}
            source.p=s;
        }
        return source->QueryInterface(id,out);
    }
    STDMETHODIMP ShutdownObject() override {
        Lock guard(mutex);
        if(source.p){source->Shutdown();source->Release();source.p=nullptr;}return S_OK;
    }
    STDMETHODIMP DetachObject() override {
        Lock guard(mutex);if(source.p){source->Release();source.p=nullptr;}return S_OK;
    }
    STDMETHODIMP GetItem(REFGUID guidKey, PROPVARIANT *pValue) override {return attrs->GetItem(guidKey,pValue);}
    STDMETHODIMP GetItemType(REFGUID guidKey, MF_ATTRIBUTE_TYPE *pType) override {return attrs->GetItemType(guidKey,pType);}
    STDMETHODIMP CompareItem(REFGUID guidKey, REFPROPVARIANT Value, BOOL *pbResult) override {return attrs->CompareItem(guidKey,Value,pbResult);}
    STDMETHODIMP Compare(IMFAttributes *pTheirs, MF_ATTRIBUTES_MATCH_TYPE MatchType, BOOL *pbResult) override {return attrs->Compare(pTheirs,MatchType,pbResult);}
    STDMETHODIMP GetUINT32(REFGUID guidKey, UINT32 *punValue) override {return attrs->GetUINT32(guidKey,punValue);}
    STDMETHODIMP GetUINT64(REFGUID guidKey, UINT64 *punValue) override {return attrs->GetUINT64(guidKey,punValue);}
    STDMETHODIMP GetDouble(REFGUID guidKey, double *pfValue) override {return attrs->GetDouble(guidKey,pfValue);}
    STDMETHODIMP GetGUID(REFGUID guidKey, GUID *pguidValue) override {return attrs->GetGUID(guidKey,pguidValue);}
    STDMETHODIMP GetStringLength(REFGUID guidKey, UINT32 *pcchLength) override {return attrs->GetStringLength(guidKey,pcchLength);}
    STDMETHODIMP GetString(REFGUID guidKey, LPWSTR pwszValue, UINT32 cchBufSize, UINT32 *pcchLength) override {return attrs->GetString(guidKey,pwszValue,cchBufSize,pcchLength);}
    STDMETHODIMP GetAllocatedString(REFGUID guidKey, LPWSTR *ppwszValue, UINT32 *pcchLength) override {return attrs->GetAllocatedString(guidKey,ppwszValue,pcchLength);}
    STDMETHODIMP GetBlobSize(REFGUID guidKey, UINT32 *pcbBlobSize) override {return attrs->GetBlobSize(guidKey,pcbBlobSize);}
    STDMETHODIMP GetBlob(REFGUID guidKey, UINT8 *pBuf, UINT32 cbBufSize, UINT32 *pcbBlobSize) override {return attrs->GetBlob(guidKey,pBuf,cbBufSize,pcbBlobSize);}
    STDMETHODIMP GetAllocatedBlob(REFGUID guidKey, UINT8 **ppBuf, UINT32 *pcbSize) override {return attrs->GetAllocatedBlob(guidKey,ppBuf,pcbSize);}
    STDMETHODIMP GetUnknown(REFGUID guidKey, REFIID riid, LPVOID *ppv) override {return attrs->GetUnknown(guidKey,riid,ppv);}
    STDMETHODIMP SetItem(REFGUID guidKey, REFPROPVARIANT Value) override {return attrs->SetItem(guidKey,Value);}
    STDMETHODIMP DeleteItem(REFGUID guidKey) override {return attrs->DeleteItem(guidKey);}
    STDMETHODIMP DeleteAllItems() override {return attrs->DeleteAllItems();}
    STDMETHODIMP SetUINT32(REFGUID guidKey, UINT32 unValue) override {return attrs->SetUINT32(guidKey,unValue);}
    STDMETHODIMP SetUINT64(REFGUID guidKey, UINT64 unValue) override {return attrs->SetUINT64(guidKey,unValue);}
    STDMETHODIMP SetDouble(REFGUID guidKey, double fValue) override {return attrs->SetDouble(guidKey,fValue);}
    STDMETHODIMP SetGUID(REFGUID guidKey, REFGUID guidValue) override {return attrs->SetGUID(guidKey,guidValue);}
    STDMETHODIMP SetString(REFGUID guidKey, LPCWSTR wszValue) override {return attrs->SetString(guidKey,wszValue);}
    STDMETHODIMP SetBlob(REFGUID guidKey, const UINT8 *pBuf, UINT32 cbBufSize) override {return attrs->SetBlob(guidKey,pBuf,cbBufSize);}
    STDMETHODIMP SetUnknown(REFGUID guidKey, IUnknown *pUnknown) override {return attrs->SetUnknown(guidKey,pUnknown);}
    STDMETHODIMP LockStore() override {return attrs->LockStore();}
    STDMETHODIMP UnlockStore() override {return attrs->UnlockStore();}
    STDMETHODIMP GetCount(UINT32 *pcItems) override {return attrs->GetCount(pcItems);}
    STDMETHODIMP GetItemByIndex(UINT32 unIndex, GUID *pguidKey, PROPVARIANT *pValue) override {return attrs->GetItemByIndex(unIndex,pguidKey,pValue);}
    STDMETHODIMP CopyAllItems(IMFAttributes *pDest) override {return attrs->CopyAllItems(pDest);}
};
struct Factory final: IClassFactory {
    LIFETIME(Factory)
    STDMETHODIMP QueryInterface(REFIID id,void** out) override {
        if(!out)return E_POINTER;*out=nullptr;
        if(!eq(id,IID_IUnknown)&&!eq(id,IID_IClassFactory))return E_NOINTERFACE;
        *out=this;AddRef();return S_OK;
    }
    STDMETHODIMP LockServer(BOOL yes) override {
        if(yes)InterlockedIncrement(&objects);else InterlockedDecrement(&objects);return S_OK;
    }
    STDMETHODIMP CreateInstance(IUnknown* outer,REFIID id,void** out) override {
        if(!out)return E_POINTER;*out=nullptr;if(outer)return CLASS_E_NOAGGREGATION;
        auto act=create<Activation>();if(!act)return E_OUTOFMEMORY;
        HRESULT hr=MFCreateAttributes(&act->attrs.p,8);
        if(SUCCEEDED(hr))hr=act->QueryInterface(id,out);
        act->Release();return hr;
    }
};
EXPORT DllGetClassObject(REFCLSID key,REFIID id,void** out){
    if(!out)return E_POINTER;*out=nullptr;
    if(!eq(key,cls))return CLASS_E_CLASSNOTAVAILABLE;
    auto f=create<Factory>();if(!f)return E_OUTOFMEMORY;
    auto hr=f->QueryInterface(id,out);f->Release();return hr;
}
EXPORT DllCanUnloadNow(){return InterlockedCompareExchange(&objects,0,0)==0?S_OK:S_FALSE;}
