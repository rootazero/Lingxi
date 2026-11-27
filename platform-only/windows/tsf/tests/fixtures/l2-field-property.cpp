// Standalone TSF diagnostic. Never linked into or registered as a TIP.
#include <windows.h>
#include <msctf.h>
#include <oleauto.h>
#include <olectl.h>
#include <textstor.h>
#include <wrl/client.h>

// Instantiate GUID_PROP_INPUTSCOPE from the SDK for this standalone EXE.
#include <initguid.h>
#include <inputscope.h>

#include <algorithm>
#include <cstdio>
#include <new>
#include <stdexcept>

using Microsoft::WRL::ComPtr;

namespace {
// Reserved for this fixture; the value is a generation, not an authorization.
constexpr GUID kFixtureProperty = {0xba51eac3, 0xd687, 0x438b,
                                  {0xb1, 0xaf, 0xf9, 0x57, 0x2b, 0x9e, 0x14, 0xfc}};
constexpr LONG kLength = 8;
constexpr LONG kFirstGeneration = 101;

void check(HRESULT result, const char* step) {
    if (FAILED(result)) {
        std::fprintf(stderr, "%s: HRESULT 0x%08lX\n", step, static_cast<unsigned long>(result));
        throw std::runtime_error(step);
    }
}

void require(bool condition, const char* step) {
    if (!condition) {
        throw std::runtime_error(step);
    }
}

class Scope final : public ITfInputScope {
public:
    explicit Scope(InputScope scope) : scope_(scope) {}

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** out) override {
        *out = nullptr;
        if (id != IID_IUnknown && id != __uuidof(ITfInputScope)) return E_NOINTERFACE;
        *out = static_cast<ITfInputScope*>(this);
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++refs_; }
    ULONG STDMETHODCALLTYPE Release() override {
        auto refs = --refs_;
        if (refs == 0) delete this;
        return refs;
    }
    HRESULT STDMETHODCALLTYPE GetInputScopes(InputScope** scopes, UINT* count) override {
        *count = 0;
        *scopes = static_cast<InputScope*>(CoTaskMemAlloc(sizeof(InputScope)));
        if (!*scopes) return E_OUTOFMEMORY;
        **scopes = scope_;
        *count = 1;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPhrase(BSTR**, UINT*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetRegularExpression(BSTR*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetSRGS(BSTR*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetXML(BSTR*) override { return E_NOTIMPL; }

private:
    ULONG refs_ = 1;
    InputScope scope_;
};

// Fixed-width, synthetic text store. Only metadata can change in this fixture.
class Store final : public ITextStoreACP {
public:
    explicit Store(HWND window) : window_(window) {}

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** out) override {
        *out = nullptr;
        if (id != IID_IUnknown && id != __uuidof(ITextStoreACP)) return E_NOINTERFACE;
        *out = static_cast<ITextStoreACP*>(this);
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++refs_; }
    ULONG STDMETHODCALLTYPE Release() override {
        auto refs = --refs_;
        if (refs == 0) delete this;
        return refs;
    }
    HRESULT STDMETHODCALLTYPE AdviseSink(REFIID id, IUnknown* sink, DWORD) override {
        if (id != __uuidof(ITextStoreACPSink)) return E_INVALIDARG;
        if (sink_) return CONNECT_E_ADVISELIMIT;
        return sink->QueryInterface(IID_PPV_ARGS(&sink_));
    }
    HRESULT STDMETHODCALLTYPE UnadviseSink(IUnknown* sink) override {
        ComPtr<IUnknown> requested, current;
        if (!sink_ || FAILED(sink->QueryInterface(IID_PPV_ARGS(&requested))) ||
            FAILED(sink_.As(&current)) || requested.Get() != current.Get()) {
            return CONNECT_E_NOCONNECTION;
        }
        sink_.Reset();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE RequestLock(DWORD flags, HRESULT* result) override {
        if (!sink_) return E_UNEXPECTED;
        if (locked_) {
            // The probe requests only synchronous edit sessions.
            *result = TS_E_SYNCHRONOUS;
            return S_OK;
        }
        locked_ = true;
        *result = sink_->OnLockGranted(flags & TS_LF_READWRITE);
        locked_ = false;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetStatus(TS_STATUS* status) override {
        *status = {0, TS_SS_NOHIDDENTEXT};
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE QueryInsert(LONG start, LONG end, ULONG, LONG* first,
                                          LONG* last) override {
        if (!valid(start, end)) return TS_E_INVALIDPOS;
        *first = start;
        *last = end;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetSelection(ULONG index, ULONG count,
                                           TS_SELECTION_ACP* selection, ULONG* fetched) override {
        if (!locked_) return TS_E_NOLOCK;
        *fetched = 0;
        if (count && (index == TS_DEFAULT_SELECTION || index == 0)) {
            *selection = {1, 1, {TS_AE_NONE, FALSE}};
            *fetched = 1;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetSelection(ULONG, const TS_SELECTION_ACP*) override {
        return E_NOTIMPL;
    }
    HRESULT STDMETHODCALLTYPE GetText(LONG start, LONG end, WCHAR* text, ULONG capacity,
                                      ULONG* written, TS_RUNINFO* runs, ULONG run_capacity,
                                      ULONG* run_count, LONG* next) override {
        ++text_reads;
        if (!locked_) return TS_E_NOLOCK;
        if (end == -1) end = kLength;
        if (!valid(start, end)) return TS_E_INVALIDPOS;
        const auto count = std::min(capacity, static_cast<ULONG>(end - start));
        if (count) std::fill_n(text, count, L'x');
        *written = count;
        *next = capacity == 0 && run_capacity ? end : start + static_cast<LONG>(count);
        *run_count = 0;
        if (run_capacity && *next > start) {
            runs[0] = {static_cast<ULONG>(*next - start), TS_RT_PLAIN};
            *run_count = 1;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetEndACP(LONG* length) override {
        if (!locked_) return TS_E_NOLOCK;
        *length = kLength;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetActiveView(TsViewCookie* view) override {
        *view = 1;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetWnd(TsViewCookie view, HWND* window) override {
        if (view != 1) return E_INVALIDARG;
        *window = window_;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE RequestSupportedAttrs(DWORD, ULONG count, const TS_ATTRID* ids) override {
        return request_attribute(0, count, ids);
    }
    HRESULT STDMETHODCALLTYPE RequestAttrsAtPosition(LONG pos, ULONG count, const TS_ATTRID* ids, DWORD) override {
        return request_attribute(pos, count, ids);
    }
    HRESULT STDMETHODCALLTYPE RetrieveRequestedAttrs(ULONG count, TS_ATTRVAL* values, ULONG* fetched) override {
        *fetched = 0;
        if (*fetched < count && declaration_requested_) {
            auto& value = values[(*fetched)++];
            value = {};
            value.idAttr = kFixtureProperty;
            // TSF asks for the start ACP, not the full requested span.
            if (generation && 0 <= attribute_position_ && attribute_position_ < 3) {
                value.varValue.vt = VT_I4;
                value.varValue.lVal = generation;
            }
            declaration_requested_ = false;
        }
        if (*fetched < count && scope_requested_) {
            auto& value = values[(*fetched)++];
            value = {};
            value.idAttr = GUID_PROP_INPUTSCOPE;
            auto* scope = new (std::nothrow) Scope(attribute_position_ < 3 ? IS_DEFAULT : IS_PASSWORD);
            if (!scope) return E_OUTOFMEMORY;
            value.varValue.vt = VT_UNKNOWN;
            value.varValue.punkVal = scope;
            scope_requested_ = false;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetText(DWORD, LONG, LONG, const WCHAR*, ULONG, TS_TEXTCHANGE*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetFormattedText(LONG, LONG, IDataObject**) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetEmbedded(LONG, REFGUID, REFIID, IUnknown**) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE QueryInsertEmbedded(const GUID*, const FORMATETC*, BOOL*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE InsertEmbedded(DWORD, LONG, LONG, IDataObject*, TS_TEXTCHANGE*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE InsertTextAtSelection(DWORD, const WCHAR*, ULONG, LONG*, LONG*, TS_TEXTCHANGE*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE InsertEmbeddedAtSelection(DWORD, IDataObject*, LONG*, LONG*, TS_TEXTCHANGE*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE RequestAttrsTransitioningAtPosition(LONG, ULONG, const TS_ATTRID*, DWORD) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE FindNextAttrTransition(LONG, LONG, ULONG, const TS_ATTRID*, DWORD, LONG*, BOOL*, LONG*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetACPFromPoint(TsViewCookie, const POINT*, DWORD, LONG*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetTextExt(TsViewCookie, LONG, LONG, RECT*, BOOL*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetScreenExt(TsViewCookie, RECT*) override { return E_NOTIMPL; }

    LONG generation = 0;
    unsigned text_reads = 0;
    LONG last_attribute_position() const { return attribute_position_; }

private:
    HRESULT request_attribute(LONG pos, ULONG count, const TS_ATTRID* ids) {
        const auto requested = [&](REFGUID attribute) {
            return count == 0 || std::find(ids, ids + count, attribute) != ids + count;
        };
        declaration_requested_ = requested(kFixtureProperty);
        scope_requested_ = requested(GUID_PROP_INPUTSCOPE);
        attribute_position_ = pos;
        return S_OK;
    }
    static bool valid(LONG start, LONG end) {
        return 0 <= start && start <= end && end <= kLength;
    }
    ULONG refs_ = 1;
    HWND window_;
    ComPtr<ITextStoreACPSink> sink_;
    bool locked_ = false;
    bool declaration_requested_ = false;
    bool scope_requested_ = false;
    LONG attribute_position_ = 0;
};

template <class Callback>
class Session final : public ITfEditSession {
public:
    explicit Session(Callback callback) : callback_(callback) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** out) override {
        *out = nullptr;
        if (id != IID_IUnknown && id != __uuidof(ITfEditSession)) return E_NOINTERFACE;
        *out = static_cast<ITfEditSession*>(this);
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++refs_; }
    ULONG STDMETHODCALLTYPE Release() override {
        auto refs = --refs_;
        if (refs == 0) delete this;
        return refs;
    }
    HRESULT STDMETHODCALLTYPE DoEditSession(TfEditCookie cookie) noexcept override {
        try {
            callback_(cookie);
            return S_OK;
        } catch (const std::exception& error) {
            std::fprintf(stderr, "edit session: %s\n", error.what());
            return E_FAIL;
        }
    }

private:
    ULONG refs_ = 1;
    Callback callback_;
};

template <class Callback>
void edit(ITfContext* context, TfClientId client, DWORD mode, Callback callback) {
    ComPtr<ITfEditSession> session;
    session.Attach(new Session<Callback>(callback));
    HRESULT session_result = E_UNEXPECTED;
    check(context->RequestEditSession(client, session.Get(), TF_ES_SYNC | mode, &session_result),
          "RequestEditSession");
    check(session_result, "synchronous edit");
}

ComPtr<ITfRangeACP> range(ITfContext* context, TfEditCookie cookie, LONG start, LONG length) {
    ComPtr<ITfRange> base;
    check(context->GetStart(cookie, &base), "GetStart");
    ComPtr<ITfRangeACP> result;
    check(base.As(&result), "ITfRangeACP");
    check(result->SetExtent(start, length), "SetExtent");
    return result;
}

struct Variant {
    VARIANT value{};
    ~Variant() { VariantClear(&value); }
};

void read_value(ITfReadOnlyProperty* property, ITfRange* requested, TfEditCookie cookie, LONG expected) {
    Variant value;
    check(property->GetValue(cookie, requested, &value.value), "GetValue");
    if (expected) {
        require(value.value.vt == VT_I4 && value.value.lVal == expected,
                "declared range did not return the expected generation");
    } else {
        require(value.value.vt == VT_EMPTY, "undeclared range returned a generation");
    }
}

struct Apartment {
    Apartment() { check(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED), "CoInitializeEx"); }
    ~Apartment() { CoUninitialize(); }
};

struct Window {
    HWND handle = CreateWindowExW(0, L"STATIC", L"Lingxi TSF synthetic-field fixture", WS_POPUP,
                                  0, 0, 120, 80, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    ~Window() { if (handle) DestroyWindow(handle); }
};

void read_scope(ITfReadOnlyProperty* property, ITfRange* range, TfEditCookie cookie, InputScope expected) {
    Variant variant;
    check(property->GetValue(cookie, range, &variant.value), "GetValue(GUID_PROP_INPUTSCOPE)");
    require(variant.value.vt == VT_UNKNOWN && variant.value.punkVal, "expected an input scope object");
    ComPtr<ITfInputScope> scope;
    check(variant.value.punkVal->QueryInterface(IID_PPV_ARGS(&scope)), "QueryInterface(ITfInputScope)");
    InputScope* values = nullptr;
    UINT count = 0;
    const HRESULT result = scope->GetInputScopes(&values, &count);
    const bool matches = values && count == 1 && *values == expected;
    CoTaskMemFree(values);
    check(result, "GetInputScopes");
    require(matches, "unexpected input scope");
}

struct ThreadManager {
    ComPtr<ITfThreadMgrEx> manager;
    TfClientId client = TF_CLIENTID_NULL;
    ThreadManager() {
        check(CoCreateInstance(CLSID_TF_ThreadMgr, nullptr, CLSCTX_INPROC_SERVER,
                               IID_PPV_ARGS(&manager)), "CoCreateInstance(TF_ThreadMgr)");
        check(manager->ActivateEx(&client, TF_TMAE_NOACTIVATETIP), "ActivateEx(NOACTIVATETIP)");
    }
    ~ThreadManager() { manager->Deactivate(); }
};

void probe() {
    Apartment apartment;
    Window window;
    require(window.handle != nullptr, "CreateWindowExW");
    ThreadManager tsf;
    ComPtr<Store> store;
    store.Attach(new Store(window.handle));
    ComPtr<ITfDocumentMgr> document;
    check(tsf.manager->CreateDocumentMgr(&document), "CreateDocumentMgr");
    ComPtr<ITfContext> context;
    TfEditCookie owner_cookie = TF_INVALID_EDIT_COOKIE;
    check(document->CreateContext(tsf.client, 0, static_cast<ITextStoreACP*>(store.Get()), &context, &owner_cookie), "CreateContext");
    check(document->Push(context.Get()), "Push");

    edit(context.Get(), tsf.client, TF_ES_READ, [&](TfEditCookie cookie) {
        ComPtr<ITfContextView> view;
        check(context->GetActiveView(&view), "GetActiveView");
        HWND actual = nullptr;
        check(view->GetWnd(&actual), "GetWnd");
        DWORD pid = 0;
        require(actual == window.handle && GetWindowThreadProcessId(actual, &pid) &&
                pid == GetCurrentProcessId(), "context view is not the owned window");
        ComPtr<ITfProperty> built_in, custom;
        check(context->GetProperty(GUID_PROP_ATTRIBUTE, &built_in), "GetProperty(GUID_PROP_ATTRIBUTE)");
        require(built_in != nullptr, "built-in property lookup did not return an interface");
        const HRESULT result = context->GetProperty(kFixtureProperty, &custom);
        std::printf("GetProperty(custom text property) = 0x%08lX\n",
                    static_cast<unsigned long>(result));
        ComPtr<ITfReadOnlyProperty> app;
        check(context->GetAppProperty(kFixtureProperty, &app), "GetAppProperty(custom owner property)");
        require(app != nullptr, "owner property lookup did not return an interface");
        read_value(app.Get(), range(context.Get(), cookie, 0, 3).Get(), cookie, 0);
    });

    store->generation = kFirstGeneration;
    ComPtr<ITfReadOnlyProperty> app;
    ComPtr<ITfRangeACP> first;
    TfEditCookie expired = TF_INVALID_EDIT_COOKIE;
    edit(context.Get(), tsf.client, TF_ES_READ, [&](TfEditCookie cookie) {
        expired = cookie;
        check(context->GetAppProperty(kFixtureProperty, &app), "GetAppProperty(published)");
        require(app != nullptr, "published owner property lookup did not return an interface");
        first = range(context.Get(), cookie, 0, 3);
        auto straddling = range(context.Get(), cookie, 1, 5);
        auto disjoint = range(context.Get(), cookie, 4, 3);
        auto caret = range(context.Get(), cookie, 2, 0);
        const unsigned reads = store->text_reads;
        read_value(app.Get(), first.Get(), cookie, kFirstGeneration);
        require(store->last_attribute_position() == 0, "expected start ACP 0");
        read_value(app.Get(), disjoint.Get(), cookie, 0);
        require(store->last_attribute_position() == 4, "expected disjoint start ACP 4");
        read_value(app.Get(), straddling.Get(), cookie, kFirstGeneration);
        require(store->last_attribute_position() == 1, "expected straddling start ACP 1");
        read_value(app.Get(), caret.Get(), cookie, kFirstGeneration);
        require(store->last_attribute_position() == 2, "expected collapsed ACP 2");
        ComPtr<ITfReadOnlyProperty> scope;
        check(context->GetAppProperty(GUID_PROP_INPUTSCOPE, &scope), "GetAppProperty(GUID_PROP_INPUTSCOPE)");
        require(scope != nullptr, "input scope lookup did not return an interface");
        read_scope(scope.Get(), first.Get(), cookie, IS_DEFAULT);
        read_scope(scope.Get(), straddling.Get(), cookie, IS_DEFAULT);
        read_scope(scope.Get(), disjoint.Get(), cookie, IS_PASSWORD);
        std::puts("the straddling range also returns the start scope, omitting the password suffix");
        require(store->text_reads == reads, "reading the metadata requested text");
        std::puts("start-ACP attribute is returned for both collapsed and straddling ranges");
        std::puts("property reads did not request text");
    });
    Variant stale;
    HRESULT stale_result = app->GetValue(expired, first.Get(), &stale.value);
    std::printf("ended edit cookie: HRESULT 0x%08lX, vt=%u\n",
                static_cast<unsigned long>(stale_result), static_cast<unsigned>(stale.value.vt));
    require(stale_result == TF_E_NOLOCK && stale.value.vt == VT_EMPTY,
            "expected ended edit cookie to return TF_E_NOLOCK and no value");

    store->generation = 0;
    edit(context.Get(), tsf.client, TF_ES_READ, [&](TfEditCookie cookie) {
        read_value(app.Get(), first.Get(), cookie, 0);
    });
    check(document->Pop(TF_POPF_ALL), "Pop");
    std::printf("fresh edit session observes owner revocation; fixture pid=%lu\n", GetCurrentProcessId());

    // The same GUID and value can be declared by a different context. The
    // property is not itself proof of which field or program granted consent.
    Window other_window;
    require(other_window.handle != nullptr, "CreateWindowExW (second field)");
    ComPtr<Store> other_store;
    other_store.Attach(new Store(other_window.handle));
    other_store->generation = kFirstGeneration;
    ComPtr<ITfDocumentMgr> other_document;
    ComPtr<ITfContext> other_context;
    check(tsf.manager->CreateDocumentMgr(&other_document), "CreateDocumentMgr (second field)");
    check(other_document->CreateContext(tsf.client, 0, other_store.Get(), &other_context, &owner_cookie),
          "CreateContext (second field)");
    check(other_document->Push(other_context.Get()), "Push (second field)");
    edit(other_context.Get(), tsf.client, TF_ES_READ, [&](TfEditCookie cookie) {
        ComPtr<ITfReadOnlyProperty> copied;
        check(other_context->GetAppProperty(kFixtureProperty, &copied), "GetAppProperty (second field)");
        require(copied != nullptr, "second context did not expose its attribute");
        read_value(copied.Get(), range(other_context.Get(), cookie, 0, 3).Get(), cookie, kFirstGeneration);
    });
    check(other_document->Pop(TF_POPF_ALL), "Pop (second field)");
    std::puts("a different context can publish an identical GUID and generation");
}
}

int main() {
    std::setvbuf(stdout, nullptr, _IONBF, 0);
    try {
        probe();
        return 0;
    } catch (const std::exception& error) {
        std::fprintf(stderr, "%s\n", error.what());
        return 1;
    }
}
