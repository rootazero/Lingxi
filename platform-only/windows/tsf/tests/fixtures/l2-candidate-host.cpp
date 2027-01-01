// Loaded only by the isolated Rust test executable. No COM registration.
#include <windows.h>
#include <msctf.h>
#include <wrl/client.h>
#include <cwchar>
using Microsoft::WRL::ComPtr;

// The document manager owns the in-memory TSF store. Keep the actual context
// as a capability instead of trusting a property GUID or a generation alone.
extern "C" __declspec(dllexport) HRESULT make_document(ITfThreadMgr* manager, TfClientId client,
    ITfDocumentMgr** document, ITfContext** context) {
    ComPtr<ITfDocumentMgr> doc;
    ComPtr<ITfContext> edit;
    TfEditCookie cookie{};
    HRESULT hr = manager->CreateDocumentMgr(&doc);
    if (SUCCEEDED(hr)) hr = doc->CreateContext(client, 0, nullptr, &edit, &cookie);
    if (SUCCEEDED(hr)) hr = doc->Push(edit.Get());
    if (SUCCEEDED(hr)) hr = manager->SetFocus(doc.Get());
    if (FAILED(hr)) return hr;
    *document = doc.Detach();
    *context = edit.Detach();
    return S_OK;
}

extern "C" __declspec(dllexport) BOOL select_cell(HWND popup, LONG x, LONG y) {
    DWORD process{};
    if (GetWindowThreadProcessId(popup, &process) != GetCurrentThreadId() ||
        process != GetCurrentProcessId() || !IsWindowVisible(popup)) return FALSE;
    wchar_t name[512]{};
    if (!GetWindowTextW(popup, name, 512) || !std::wcsstr(name, L"\u2726 \u533f")) return FALSE;
    const auto point = MAKELPARAM(x, y);
    SendMessageW(popup, WM_LBUTTONDOWN, MK_LBUTTON, point);
    SendMessageW(popup, WM_LBUTTONUP, 0, point);
    return TRUE;
}

extern "C" __declspec(dllexport) BOOL verify_buffer(ITfContext* context, TfEditCookie cookie, WCHAR expected) {
    ComPtr<ITfRange> text, end;
    WCHAR buffer[8]{};
    ULONG count{};
    return SUCCEEDED(context->GetStart(cookie, &text)) && SUCCEEDED(context->GetEnd(cookie, &end)) &&
        SUCCEEDED(text->ShiftEndToRange(cookie, end.Get(), TF_ANCHOR_END)) &&
        SUCCEEDED(text->GetText(cookie, 0, buffer, 8, &count)) && count == 1 && buffer[0] == expected;
}
