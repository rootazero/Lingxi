#define wmain registration_main
#include "register.cpp"
#undef wmain
#include <string>

struct FakeCategories {
  mutable unsigned mask;
  unsigned fail_add = 3;
  unsigned fail_remove = 3;
  mutable std::string removed{};

  HRESULT read(unsigned &out) const { out = mask; return S_OK; }
  HRESULT add(unsigned i) const {
    if (i == fail_add) return E_FAIL;
    mask |= 1u << i;
    return S_OK;
  }
  HRESULT remove(unsigned i) const {
    removed += static_cast<char>('0' + i);
    if (i == fail_remove) return E_ACCESSDENIED;
    mask &= ~(1u << i);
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
  FakeCategories registration{1};
  check(install(registration, [] { return E_FAIL; }) == E_FAIL && registration.mask == 1 && registration.removed == "21",
        "profile failure rolls back in reverse order");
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
  FakeCategories changed{3};
  check(FAILED(synchronize(changed, 1, added)) && !added && changed.mask == 3 && changed.removed.empty(),
        "snapshot race leaves foreign additions untouched");
  FakeCategories partial{3};
  check(restore(partial, 2) == S_OK && restore(partial, 2) == S_OK && partial.mask == 1 && partial.removed == "1",
        "restore only recorded additions once");
  FakeCategories clean{1, 2};
  check(FAILED(synchronize(clean, 1, added)) && !added && clean.mask == 1, "sync reports clean rollback");
  check(FAILED(synchronize(rollback, 3, added)) && !added, "failed before adding any bit");
  return failures;
}
