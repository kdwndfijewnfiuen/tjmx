#import <Foundation/Foundation.h>
#include "patch.h"
#include "offsets.h"
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <dlfcn.h>
#include <string.h>
#include <stdio.h>
#include <map>
#include <vector>
#include <string>

static const uint8_t *g_base = nullptr;
static intptr_t g_slide = 0;
static std::map<uint64_t, std::vector<uint8_t>> g_bak;
static std::string g_err;

static void seterr(const char *s) { g_err = s ? s : ""; }
const char *ywp_err(void) { return g_err.c_str(); }

typedef kern_return_t (*fn_vm_protect)(vm_map_t, vm_address_t, vm_size_t, boolean_t, vm_prot_t);
typedef kern_return_t (*fn_vm_read_overwrite)(vm_map_t, vm_address_t, vm_size_t, vm_address_t, vm_size_t *);
typedef void (*fn_icache)(void *, size_t);

static fn_vm_protect p_vm_protect = nullptr;
static fn_vm_read_overwrite p_vm_read = nullptr;
static fn_icache p_icache = nullptr;

static void resolve_apis(void) {
  if (!p_vm_protect)
    p_vm_protect = (fn_vm_protect)dlsym(RTLD_DEFAULT, "vm_protect");
  if (!p_vm_read)
    p_vm_read = (fn_vm_read_overwrite)dlsym(RTLD_DEFAULT, "vm_read_overwrite");
  if (!p_icache)
    p_icache = (fn_icache)dlsym(RTLD_DEFAULT, "sys_icache_invalidate");
}

static bool find_game_base(void) {
  uint32_t n = _dyld_image_count();
  for (uint32_t i = 0; i < n; i++) {
    const char *name = _dyld_get_image_name(i);
    if (!name) continue;
    const char *base = strrchr(name, '/');
    base = base ? base + 1 : name;
    if (strcmp(base, "YWP") != 0) continue;
    g_base = (const uint8_t *)_dyld_get_image_header(i);
    g_slide = _dyld_get_image_vmaddr_slide(i);
    return g_base != nullptr;
  }
  seterr("YWP not found");
  return false;
}

static uint64_t fileoff_to_va(uint64_t file_off) {
  if (!g_base) return 0;
  const mach_header_64 *hdr = (const mach_header_64 *)g_base;
  const uint8_t *p = g_base + sizeof(mach_header_64);
  for (uint32_t i = 0; i < hdr->ncmds; i++) {
    const load_command *lc = (const load_command *)p;
    if (lc->cmd == LC_SEGMENT_64) {
      const segment_command_64 *seg = (const segment_command_64 *)p;
      if (seg->filesize && file_off >= seg->fileoff &&
          file_off < seg->fileoff + seg->filesize) {
        return (uint64_t)g_slide + seg->vmaddr + (file_off - seg->fileoff);
      }
    }
    p += lc->cmdsize;
  }
  return (uint64_t)(uintptr_t)g_base + file_off;
}

static bool safe_read(uint64_t addr, void *buf, size_t len) {
  if (p_vm_read) {
    vm_size_t out = 0;
    kern_return_t kr = p_vm_read(mach_task_self(), (vm_address_t)addr, (vm_size_t)len,
                                 (vm_address_t)buf, &out);
    return kr == KERN_SUCCESS && out == len;
  }
  // fallback
  memcpy(buf, (const void *)(uintptr_t)addr, len);
  return true;
}

// 落ちないように: 必ず protect 成功後だけ書く（保護なし直書きはしない）
static bool raw_write(uint64_t addr, const void *bytes, size_t len) {
  if (!addr || len == 0 || len > 64) {
    seterr("bad args");
    return false;
  }
  resolve_apis();

  uint8_t probe[64];
  if (!safe_read(addr, probe, len)) {
    seterr("read fail (bad addr?)");
    return false;
  }
  if (memcmp(probe, bytes, len) == 0) {
    seterr("already patched");
    return true;
  }

  if (!p_vm_protect) {
    seterr("vm_protect not found");
    return false;
  }

  vm_address_t page = (vm_address_t)(addr & ~((uint64_t)PAGE_MASK));
  vm_size_t span = PAGE_SIZE * 2;

  kern_return_t kr = p_vm_protect(mach_task_self(), page, span, FALSE,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_EXECUTE);
  if (kr != KERN_SUCCESS) {
    kr = p_vm_protect(mach_task_self(), page, span, FALSE, VM_PROT_ALL);
  }
  if (kr != KERN_SUCCESS) {
    char b[64];
    snprintf(b, sizeof(b), "vm_protect fail %d (no write)", (int)kr);
    seterr(b);
    return false; // 書かずに失敗 → 落ちない
  }

  memcpy((void *)(uintptr_t)addr, bytes, len);

  p_vm_protect(mach_task_self(), page, span, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
  if (p_icache) p_icache((void *)(uintptr_t)addr, len);

  uint8_t verify[64];
  if (!safe_read(addr, verify, len) || memcmp(verify, bytes, len) != 0) {
    seterr("verify fail after write");
    return false;
  }
  seterr("write ok");
  return true;
}

bool ywp_init(void) {
  resolve_apis();
  if (g_base) return true;
  if (!find_game_base()) return false;
  seterr("init ok");
  return true;
}

bool ywp_write_fileoff(uint64_t file_off, const void *bytes, size_t len) {
  if (!ywp_init()) return false;
  uint64_t addr = fileoff_to_va(file_off);
  if (!addr) { seterr("bad va"); return false; }

  if (g_bak.find(addr) == g_bak.end()) {
    std::vector<uint8_t> old(len);
    if (!safe_read(addr, old.data(), len)) {
      seterr("backup read fail");
      return false;
    }
    g_bak[addr] = old;
  }
  return raw_write(addr, bytes, len);
}

static bool restore(uint64_t file_off) {
  uint64_t addr = fileoff_to_va(file_off);
  auto it = g_bak.find(addr);
  if (it == g_bak.end()) { seterr("no bak"); return false; }
  return raw_write(addr, it->second.data(), it->second.size());
}

static bool patch_hex(uint64_t off, const char *hex, bool on) {
  if (!on) return restore(off);
  size_t n = strlen(hex) / 2;
  if (n == 0 || n > 32) { seterr("bad hex"); return false; }
  std::vector<uint8_t> buf(n);
  for (size_t i = 0; i < n; i++) {
    unsigned v = 0;
    sscanf(hex + i * 2, "%2x", &v);
    buf[i] = (uint8_t)v;
  }
  return ywp_write_fileoff(off, buf.data(), n);
}

bool ywp_apply(const char *name, bool on) {
  if (!name || !ywp_init()) return false;

  // 落ちやすい複合パッチは後回し。単発から。
  if (!strcmp(name, "onepan")) return patch_hex(ywp::off::HP, "49010A4B", on);
  if (!strcmp(name, "invincible")) return patch_hex(ywp::off::Invincible, "E0031FAA", on);
  if (!strcmp(name, "skill")) return patch_hex(ywp::off::Skill, "E103261E", on);
  if (!strcmp(name, "fever")) return patch_hex(ywp::off::Fever, "E8031F2A", on);
  if (!strcmp(name, "bonus")) return patch_hex(ywp::off::Bonus, "3F00086B", on);
  if (!strcmp(name, "nodrop")) return patch_hex(ywp::off::NoDrop, "00008052", on);
  if (!strcmp(name, "straight")) return patch_hex(ywp::off::Straight, "E203271E", on);
  if (!strcmp(name, "result_skip")) return patch_hex(ywp::off::ResultSkip, "1F040071", on);

  if (!strcmp(name, "speed3")) {
    // 複数箇所。1つでも失敗したらそこで止める（中途半端な書き換えを減らす）
    if (!patch_hex(ywp::off::SpeedCave + 0x00, "0008611E", on)) return false;
    uint32_t w = (0x1E601000u | (0x08u << 13) | 2u);
    uint8_t b[4] = {(uint8_t)w, (uint8_t)(w >> 8), (uint8_t)(w >> 16), (uint8_t)(w >> 24)};
    if (on) {
      if (!ywp_write_fileoff(ywp::off::SpeedCave + 0x04, b, 4)) return false;
    } else {
      if (!restore(ywp::off::SpeedCave + 0x04)) return false;
    }
    if (!patch_hex(ywp::off::SpeedCave + 0x08, "0008621E", on)) return false;
    if (!patch_hex(ywp::off::SpeedCave + 0x0C, "872B1914", on)) return false;
    if (!patch_hex(ywp::off::SpeedJump, "77D4E617", on)) return false;
    return true;
  }

  seterr("unknown");
  return false;
}
