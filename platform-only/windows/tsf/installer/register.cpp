#include <windows.h>
#include <msctf.h>
#include <wrl/client.h>
#include <cwchar>

using Microsoft::WRL::ComPtr;
constexpr CLSID tip = {0xe5e8dd65,0x01dd,0x4282,{0x80,0x54,0x98,0x6a,0x07,0x6c,0xdd,0xa8}};
constexpr GUID profile = {0x94168a91,0x3530,0x456b,{0xb0,0x4c,0x5a,0x3e,0x02,0x67,0xaa,0x8f}};
constexpr LANGID language = 0x0804;
constexpr wchar_t description[] = L"\u7075\u7280";
// Declare only what the DLL implements: no secure-mode, COM-less or UI-less support.
const GUID *const capabilities[] = {
  &GUID_TFCAT_TIP_KEYBOARD,
  &GUID_TFCAT_TIPCAP_IMMERSIVESUPPORT,
  &GUID_TFCAT_TIPCAP_SYSTRAYSUPPORT,
};

HRESULT unregister_capabilities(ITfCategoryMgr *categories) {
  // Releases before 2026-12-30 registered only the keyboard category, so the others may be absent.
  for (const GUID *capability : capabilities) {
    const HRESULT hr = categories->UnregisterCategory(tip, *capability, tip);
    if (FAILED(hr) && *capability == GUID_TFCAT_TIP_KEYBOARD) return hr;
  }
  return S_OK;
}

int wmain(int argc, wchar_t **argv) {
  const bool add = argc == 3 && wcscmp(argv[1], L"install") == 0;
  const bool remove = argc == 2 && wcscmp(argv[1], L"remove") == 0;
  if (!add && !remove) return 2;
  const HRESULT init = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  if (FAILED(init)) return 3;
  const HRESULT result = [&]() -> HRESULT {
    ComPtr<ITfInputProcessorProfileMgr> profiles;
    ComPtr<ITfCategoryMgr> categories;
    HRESULT hr = CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&profiles));
    if (FAILED(hr)) return hr;
    hr = CoCreateInstance(CLSID_TF_CategoryMgr, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&categories));
    if (FAILED(hr)) return hr;
    if (remove) {
      hr = profiles->UnregisterProfile(tip, language, profile, 0);
      if (FAILED(hr)) return hr;
      hr = unregister_capabilities(categories.Get());
      if (FAILED(hr)) return hr;
      ComPtr<ITfInputProcessorProfiles> services;
      hr = CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&services));
      if (FAILED(hr)) return hr;
      // UnregisterProfile removes the language profile but can leave service/category containers.
      return services->Unregister(tip);
    }
    for (const GUID *capability : capabilities) {
      hr = categories->RegisterCategory(tip, *capability, tip);
      if (FAILED(hr)) {
        unregister_capabilities(categories.Get());
        return hr;
      }
    }
    hr = profiles->RegisterProfile(tip, language, profile, description, ARRAYSIZE(description)-1,
      argv[2], static_cast<ULONG>(wcslen(argv[2])), 0, nullptr, 0, TRUE, 0);
    if (FAILED(hr)) unregister_capabilities(categories.Get());
    return hr;
  }();
  CoUninitialize();
  return static_cast<int>(result);
}
