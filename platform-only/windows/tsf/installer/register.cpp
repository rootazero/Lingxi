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

// Distinguish a returned mask (including zero) from a process exit or HRESULT.
constexpr DWORD mask_exit = 0x4d530000;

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

  // TSF caches the first enumeration even across category managers in one process.
  HRESULT read_fresh(unsigned &mask) const {
    wchar_t path[32768];
    const DWORD length = GetModuleFileNameW(nullptr, path, ARRAYSIZE(path));
    if (!length || length == ARRAYSIZE(path)) return HRESULT_FROM_WIN32(GetLastError());
    wchar_t command[] = L"register read-mask";
    STARTUPINFOW startup{};
    startup.cb = sizeof(startup);
    PROCESS_INFORMATION child{};
    if (!CreateProcessW(path, command, nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, nullptr, &startup, &child))
      return HRESULT_FROM_WIN32(GetLastError());
    CloseHandle(child.hThread);
    DWORD code = 0;
    const bool finished = WaitForSingleObject(child.hProcess, INFINITE) == WAIT_OBJECT_0 &&
                          GetExitCodeProcess(child.hProcess, &code);
    const HRESULT hr = finished ? S_OK : HRESULT_FROM_WIN32(GetLastError());
    CloseHandle(child.hProcess);
    if (FAILED(hr)) return hr;
    if ((code & ~all) != mask_exit) return FAILED(code) ? static_cast<HRESULT>(code) : E_FAIL;
    mask = code & all;
    return S_OK;
  }

  HRESULT add(unsigned index) const { return manager->RegisterCategory(tip, *capabilities[index], tip); }
  HRESULT remove(unsigned index) const { return manager->UnregisterCategory(tip, *capabilities[index], tip); }
};

template<class Store>
HRESULT verify(const Store &store, unsigned expected, bool fresh = false) {
  unsigned current;
  const HRESULT hr = fresh ? store.read_fresh(current) : store.read(current);
  if (FAILED(hr)) return hr;
  return current == expected ? S_OK : E_FAIL;
}

template<class Store>
HRESULT undo(const Store &store, unsigned added, unsigned *removed = nullptr) {
  HRESULT result = S_OK;
  for (unsigned i = ARRAYSIZE(capabilities); i-- > 0;) {
    if (!(added & (1u << i))) continue;
    const HRESULT hr = store.remove(i);
    if (SUCCEEDED(hr) && removed) *removed |= 1u << i;
    if (FAILED(hr) && SUCCEEDED(result)) result = hr;
  }
  return result;
}

template<class Store>
HRESULT undo_and_verify(const Store &store, unsigned added, unsigned current = all) {
  HRESULT hr = undo(store, current & added);
  if (FAILED(hr)) return hr;
  hr = store.read_fresh(current);
  if (FAILED(hr)) return hr;
  return (current & added) ? E_FAIL : S_OK;
}

template<class Store>
HRESULT restore(const Store &store, unsigned added) {
  unsigned current;
  const HRESULT hr = store.read(current);
  if (FAILED(hr)) return hr;
  return undo_and_verify(store, added, current);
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
  if (SUCCEEDED(hr)) hr = verify(store, all, true);
  if (FAILED(hr) && added) {
    const HRESULT rollback = undo_and_verify(store, added);
    if (FAILED(rollback)) return rollback;
    added = 0;
  }
  return hr;
}

template<class Store>
HRESULT unregister_capabilities(const Store &store) {
  unsigned previous, removed = 0;
  HRESULT hr = store.read(previous);
  if (FAILED(hr)) return hr;
  hr = undo(store, previous, &removed);
  if (SUCCEEDED(hr)) hr = verify(store, 0, true);
  if (FAILED(hr)) {
    for (unsigned i = 0; i < ARRAYSIZE(capabilities); ++i) {
      if (!(removed & (1u << i))) continue;
      const HRESULT rollback = store.add(i);
      if (FAILED(rollback)) hr = rollback;
    }
  }
  return hr;
}

template<class Store, class RegisterProfile>
HRESULT install(const Store &store, RegisterProfile register_profile) {
  unsigned previous, added;
  HRESULT hr = store.read(previous);
  if (FAILED(hr)) return hr;
  hr = synchronize(store, previous, added);
  if (FAILED(hr)) return hr;
  hr = register_profile();
  if (FAILED(hr) && added) {
    const HRESULT rollback = undo_and_verify(store, added);
    if (FAILED(rollback)) return rollback;
  }
  return hr;
}

struct Registrations {
  ITfInputProcessorProfileMgr *profiles;
  ITfInputProcessorProfiles *services;

  // Only a completed enumeration proves absence on a retry.
  HRESULT find_profile() const {
    ComPtr<IEnumTfLanguageProfiles> entries;
    HRESULT hr = services->EnumLanguageProfiles(language, &entries);
    if (hr != S_OK || !entries) return FAILED(hr) ? hr : E_FAIL;
    TF_LANGUAGEPROFILE entry;
    ULONG fetched;
    while ((hr = entries->Next(1, &entry, &fetched)) == S_OK) {
      if (entry.clsid == tip && entry.langid == language && entry.guidProfile == profile) return S_OK;
    }
    return hr;
  }

  HRESULT find_service() const {
    ComPtr<IEnumGUID> ids;
    HRESULT hr = services->EnumInputProcessorInfo(&ids);
    if (hr != S_OK || !ids) return FAILED(hr) ? hr : E_FAIL;
    GUID id;
    while ((hr = ids->Next(1, &id, nullptr)) == S_OK) {
      if (id == tip) return S_OK;
    }
    return hr;
  }

  HRESULT remove_profile() const { return profiles->UnregisterProfile(tip, language, profile, 0); }
  HRESULT remove_service() const { return services->Unregister(tip); }
};

template<class Store, class Registry>
HRESULT uninstall(const Store &store, const Registry &registry) {
  HRESULT hr = unregister_capabilities(store);
  if (FAILED(hr)) return hr;
  hr = registry.find_profile();
  if (hr == S_OK) {
    hr = registry.remove_profile();
    if (hr != S_OK) return FAILED(hr) ? hr : E_FAIL;
  } else if (hr != S_FALSE) return hr;
  hr = registry.find_service();
  if (hr == S_FALSE) return S_OK;
  return hr == S_OK ? registry.remove_service() : hr;
}

int wmain(int argc, wchar_t **argv) {
  const bool add = argc == 3 && wcscmp(argv[1], L"install") == 0;
  const bool remove = argc == 2 && wcscmp(argv[1], L"remove") == 0;
  const bool snapshot = argc == 2 && wcscmp(argv[1], L"snapshot") == 0;
  const bool read_mask = argc == 2 && wcscmp(argv[1], L"read-mask") == 0;
  const bool check = argc == 2 && wcscmp(argv[1], L"verify") == 0;
  const bool sync = argc == 3 && wcscmp(argv[1], L"sync") == 0;
  const bool rollback = argc == 3 && wcscmp(argv[1], L"restore") == 0;
  if (!add && !remove && !snapshot && !read_mask && !check && !sync && !rollback) return 2;
  if ((sync || rollback) && (wcslen(argv[2]) != 1 || argv[2][0] < L'0' || argv[2][0] > L'7')) return 2;
  const HRESULT init = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  if (FAILED(init)) {
    if (sync) std::puts("clean");
    return static_cast<int>(init);
  }
  unsigned added = 0;
  const HRESULT result = [&]() -> HRESULT {
    ComPtr<ITfInputProcessorProfileMgr> profiles;
    ComPtr<ITfCategoryMgr> categories;
    HRESULT hr = CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&profiles));
    if (FAILED(hr)) return hr;
    hr = CoCreateInstance(CLSID_TF_CategoryMgr, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&categories));
    if (FAILED(hr)) return hr;
    const Categories store{categories.Get()};
    if (snapshot || read_mask) {
      unsigned current;
      hr = store.read(current);
      if (FAILED(hr)) return hr;
      if (read_mask) return static_cast<HRESULT>(mask_exit | current);
      return std::printf("%u\n", current) > 0 ? S_OK : E_FAIL;
    }
    if (check) return verify(store, all);
    if (sync || rollback) {
      const unsigned mask = argv[2][0] - L'0';
      return sync ? synchronize(store, mask, added) : restore(store, mask);
    }
    if (remove) {
      ComPtr<ITfInputProcessorProfiles> services;
      hr = CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&services));
      if (FAILED(hr)) return hr;
      return uninstall(store, Registrations{profiles.Get(), services.Get()});
    }
    return install(store, [&]() {
      return profiles->RegisterProfile(tip, language, profile, description, ARRAYSIZE(description)-1,
        argv[2], static_cast<ULONG>(wcslen(argv[2])), 0, nullptr, 0, TRUE, 0);
    });
  }();
  CoUninitialize();
  if (sync) {
    if (FAILED(result)) std::puts(added ? "blocked" : "clean");
    else if (std::printf("%u\n", added) <= 0) return 3;
  }
  return static_cast<int>(result);
}
