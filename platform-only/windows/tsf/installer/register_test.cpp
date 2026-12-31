#define wmain registration_main
#include "register.cpp"
#undef wmain
#include <string>

struct FakeCategories {
  mutable unsigned mask;
  unsigned fail_add = 3;
  unsigned fail_remove = 3;
  mutable std::string removed{};

  mutable unsigned reads = 0;
  unsigned fail_read = 0;
  unsigned fail_read_from = 0;
  bool cache_first = false;
  mutable unsigned cached = 0;
  bool ignore_remove = false;

  HRESULT read(unsigned &out) const {
    if (!reads) cached = mask;
    const HRESULT hr = read_fresh(out);
    if (SUCCEEDED(hr) && cache_first) out = cached;
    return hr;
  }
  HRESULT read_fresh(unsigned &out) const {
    if (++reads == fail_read || (fail_read_from && reads >= fail_read_from)) return E_FAIL;
    out = mask;
    return S_OK;
  }
  HRESULT add(unsigned i) const {
    if (i == fail_add) return E_FAIL;
    mask |= 1u << i;
    return S_OK;
  }
  HRESULT remove(unsigned i) const {
    removed += static_cast<char>('0' + i);
    if (i == fail_remove) return E_ACCESSDENIED;
    if (!ignore_remove) mask &= ~(1u << i);
    return S_OK;
  }
};

struct FakeRegistrations {
  mutable bool has_profile = true;
  mutable bool has_service = true;
  bool deny_profile = false;
  bool deny_service = false;
  bool deny_query = false;

  HRESULT find_profile() const { return deny_query ? E_FAIL : (has_profile ? S_OK : S_FALSE); }
  HRESULT find_service() const { return has_service ? S_OK : S_FALSE; }
  HRESULT remove_profile() const {
    if (!has_profile || deny_profile) return E_ACCESSDENIED;
    has_profile = false;
    return S_OK;
  }
  HRESULT remove_service() const {
    if (!has_service || has_profile || deny_service) return E_ACCESSDENIED;
    has_service = false;
    return S_OK;
  }
};

int main() {
  int failures = 0;
  auto check = [&](bool result, const char *name) {
    std::printf("%s %s\n", result ? "PASS" : "FAIL", name);
    if (!result) ++failures;
  };
  FakeCategories second{4, 1};
  check(install(second, [] { return S_OK; }) == E_FAIL && second.mask == 4 && second.removed == "0",
        "second category failure keeps third");
  FakeCategories third{1, 2};
  check(install(third, [] { return S_OK; }) == E_FAIL && third.mask == 1 && third.removed == "1",
        "third category failure keeps keyboard");
  FakeCategories unreadable{1};
  unreadable.fail_read_from = 3;
  check(install(unreadable, [] { return S_OK; }) == E_FAIL && unreadable.mask == 1 && unreadable.removed == "21",
        "persistent enumeration failure still undoes install additions");
  FakeCategories registration{1};
  check(install(registration, [] { return E_FAIL; }) == E_FAIL && registration.mask == 1 && registration.removed == "21",
        "profile failure rolls back in reverse order");
  FakeCategories profile_readback{1};
  profile_readback.fail_read = 4;
  check(install(profile_readback, [] { return E_ACCESSDENIED; }) == E_FAIL && profile_readback.mask == 1 &&
        profile_readback.removed == "21", "profile failure checks rollback readback");
  FakeCategories older{1};
  check(unregister_capabilities(older) == S_OK && older.removed == "0", "absent capabilities skipped");
  FakeCategories denied{7, 3, 2};
  check(unregister_capabilities(denied) == E_ACCESSDENIED, "unregister error propagated");
  FakeCategories rollback{1, 2, 1};
  check(install(rollback, [] { return S_OK; }) == E_ACCESSDENIED, "rollback error propagated");
  FakeCategories upgraded{1};
  unsigned added;
  check(synchronize(upgraded, 1, added) == S_OK && added == 6 && upgraded.mask == 7 &&
        synchronize(upgraded, 7, added) == S_OK && !added && restore(upgraded, 6) == S_OK &&
        upgraded.mask == 1 && upgraded.removed == "21", "sync, repeat, restore");
  FakeCategories cached_install{0};
  cached_install.cache_first = true;
  check(install(cached_install, [] { return S_OK; }) == S_OK && cached_install.mask == 7,
        "install verifies beyond the first process snapshot");
  FakeCategories cached_sync{1};
  cached_sync.cache_first = true;
  check(synchronize(cached_sync, 1, added) == S_OK && added == 6 && cached_sync.mask == 7,
        "sync verifies new capabilities despite cached enumeration");
  FakeCategories cached_restore{7};
  cached_restore.cache_first = true;
  check(restore(cached_restore, 6) == S_OK && cached_restore.mask == 1 && cached_restore.removed == "21",
        "restore verifies removal despite cached enumeration");
  FakeCategories cached_remove{7};
  cached_remove.cache_first = true;
  FakeRegistrations cached_registry;
  check(uninstall(cached_remove, cached_registry) == S_OK && !cached_remove.mask &&
        !cached_registry.has_profile && !cached_registry.has_service, "remove verifies beyond the first process snapshot");
  FakeCategories cached_rollback{1, 2};
  cached_rollback.cache_first = true;
  cached_rollback.ignore_remove = true;
  check(FAILED(synchronize(cached_rollback, 1, added)) && added == 2 && cached_rollback.mask == 3,
        "cached original mask cannot prove a failed sync rollback clean");
  FakeCategories changed{3};
  check(FAILED(synchronize(changed, 1, added)) && !added && changed.mask == 3 && changed.removed.empty(),
        "snapshot race leaves foreign additions untouched");
  FakeCategories partial{3};
  check(restore(partial, 2) == S_OK && restore(partial, 2) == S_OK && partial.mask == 1 && partial.removed == "1",
        "restore only recorded additions once");
  FakeCategories unconfirmed{1, 2};
  unconfirmed.fail_read_from = 2;
  check(FAILED(synchronize(unconfirmed, 1, added)) && added == 2 && unconfirmed.mask == 1 && unconfirmed.removed == "1",
        "unconfirmed partial rollback keeps added mask for blocked upgrade");
  FakeCategories refused{1, 2, 1};
  check(synchronize(refused, 1, added) == E_ACCESSDENIED && added == 2 && refused.mask == 3,
        "failed rollback keeps added mask for blocked upgrade");
  FakeCategories clean{1, 2};
  check(FAILED(synchronize(clean, 1, added)) && !added && clean.mask == 1, "sync reports clean rollback");
  check(FAILED(synchronize(rollback, 3, added)) && !added, "failed before adding any bit");
  for (unsigned fault = 0; fault < 4; ++fault) {
    FakeCategories store{7};
    if (fault < 2) store.fail_read = fault + 1;
    else store.fail_remove = fault - 1;
    FakeRegistrations registry;
    const bool failed = FAILED(uninstall(store, registry)) && store.mask == 7 && registry.has_profile && registry.has_service;
    store.fail_remove = 3;
    const char *names[] = {"enumeration retry", "final read retry", "immersive removal retry", "systray removal retry"};
    check(failed && uninstall(store, registry) == S_OK && !store.mask && !registry.has_profile && !registry.has_service, names[fault]);
  }
  FakeCategories store{7};
  FakeRegistrations registry;
  registry.deny_query = true;
  check(uninstall(store, registry) == E_FAIL && registry.has_profile && registry.has_service, "profile query failure blocks removal");
  registry.deny_query = false;
  registry.deny_profile = true;
  check(uninstall(store, registry) == E_ACCESSDENIED && registry.has_profile && registry.has_service, "profile failure propagated");
  registry.deny_profile = false;
  registry.deny_service = true;
  check(uninstall(store, registry) == E_ACCESSDENIED && !registry.has_profile && registry.has_service,
        "service failure after profile removal");
  registry.deny_service = false;
  check(uninstall(store, registry) == S_OK && !registry.has_service && !registry.has_profile && !store.mask,
        "retry service after profile removal");
  FakeCategories com_store{7};
  FakeRegistrations com_registry;
  bool server = true;
  auto remove_keyboard = [&](bool fail_delete) {
    if (!server || FAILED(uninstall(com_store, com_registry)) || fail_delete) return false;
    server = false;
    return true;
  };
  check(!remove_keyboard(true) && server && !com_registry.has_service && !com_registry.has_profile && !com_store.mask &&
        remove_keyboard(false) && !server, "retry after COM key deletion failed");
  return failures;
}
