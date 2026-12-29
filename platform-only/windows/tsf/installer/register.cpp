#include <windows.h>
#include <msctf.h>
#include <wrl/client.h>
#include <cwchar>
#include <cstdio>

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

constexpr unsigned all = (1u << ARRAYSIZE(capabilities)) - 1;

struct Categories {
  ITfCategoryMgr *manager;

  HRESULT read(unsigned &mask) const {
    ComPtr<IEnumGUID> ids;
    HRESULT hr = manager->EnumCategoriesInItem(tip, &ids);
    if (hr != S_OK || !ids) return FAILED(hr) ? hr : E_FAIL;
    mask = 0;
    GUID id;
    while ((hr = ids->Next(1, &id, nullptr)) == S_OK) {
      for (unsigned i = 0; i < ARRAYSIZE(capabilities); ++i) {
        if (id == *capabilities[i]) mask |= 1u << i;
      }
    }
    return hr == S_FALSE ? S_OK : hr;
  }

  HRESULT add(unsigned index) const { return manager->RegisterCategory(tip, *capabilities[index], tip); }
  HRESULT remove(unsigned index) const { return manager->UnregisterCategory(tip, *capabilities[index], tip); }
};

template<class Store>
HRESULT verify(const Store &store, unsigned expected) {
  unsigned current;
  const HRESULT hr = store.read(current);
  if (FAILED(hr)) return hr;
  return current == expected ? S_OK : E_FAIL;
}

template<class Store>
HRESULT undo(const Store &store, unsigned added) {
  HRESULT result = S_OK;
  for (unsigned i = ARRAYSIZE(capabilities); i-- > 0;) {
    if (!(added & (1u << i))) continue;
    const HRESULT hr = store.remove(i);
    if (FAILED(hr) && SUCCEEDED(result)) result = hr;
  }
  return result;
}

template<class Store>
HRESULT synchronize(const Store &store, unsigned previous, unsigned &added) {
  added = 0;
  HRESULT hr = verify(store, previous);
  if (FAILED(hr)) return hr;
  for (unsigned i = 0; i < ARRAYSIZE(capabilities); ++i) {
    if (previous & (1u << i)) continue;
    hr = store.add(i);
    if (FAILED(hr)) break;
    added |= 1u << i;
  }
  if (SUCCEEDED(hr)) hr = verify(store, all);
  if (FAILED(hr)) {
    const HRESULT rollback = undo(store, added);
    if (FAILED(rollback)) return rollback;
  }
  return hr;
}

template<class Store>
HRESULT restore(const Store &store, unsigned previous) {
  unsigned current;
  HRESULT hr = store.read(current);
  if (FAILED(hr)) return hr;
  hr = undo(store, current & ~previous);
  return FAILED(hr) ? hr : verify(store, previous);
}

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
  const bool snapshot = argc == 2 && wcscmp(argv[1], L"snapshot") == 0;
  const bool check = argc == 2 && wcscmp(argv[1], L"verify") == 0;
  const bool sync = argc == 3 && wcscmp(argv[1], L"sync") == 0;
  const bool rollback = argc == 3 && wcscmp(argv[1], L"restore") == 0;
  if (!add && !remove && !snapshot && !check && !sync && !rollback) return 2;
  if ((sync || rollback) && (wcslen(argv[2]) != 1 || argv[2][0] < L'0' || argv[2][0] > L'7')) return 2;
  const HRESULT init = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  if (FAILED(init)) return 3;
  const HRESULT result = [&]() -> HRESULT {
    ComPtr<ITfInputProcessorProfileMgr> profiles;
    ComPtr<ITfCategoryMgr> categories;
    HRESULT hr = CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&profiles));
    if (FAILED(hr)) return hr;
    hr = CoCreateInstance(CLSID_TF_CategoryMgr, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&categories));
    if (FAILED(hr)) return hr;
    const Categories store{categories.Get()};
    if (snapshot) {
      unsigned current;
      hr = store.read(current);
      if (FAILED(hr)) return hr;
      return std::printf("%u\n", current) > 0 ? S_OK : E_FAIL;
    }
    if (check) return verify(store, all);
    if (sync || rollback) {
      const unsigned previous = argv[2][0] - L'0';
      unsigned added;
      return sync ? synchronize(store, previous, added) : restore(store, previous);
    }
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
