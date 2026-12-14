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

static const uint8_t *g_base = nullptr; // mach header
static intptr_t g_slide = 0;
static std::map<uint64_t, std::vector<uint8_t>> g_bak;
static std::string g_err;

static void seterr(const char *s) { g_err = s ? s : ""; }
const char *ywp_err(void) { return g_err.c_str(); }

typedef kern_return_t (*fn_vm_protect)(vm_map_t, vm_address_t, vm_size_t, boolean_t, vm_prot_t);
typedef void (*fn_icache)(void *, size_t);
static fn_vm_protect p_vm_protect = nullptr;
static fn_icache p_icache = nullptr;

static void resolve_apis(void) {
  if (!p_vm_protect)
    p_vm_protect = (fn_vm_protect)dlsym(RTLD_DEFAULT, "vm_protect");
  if (!p_icache)
    p_icache = (fn_icache)dlsym(RTLD_DEFAULT, "sys_icache_invalidate");
}

// modmenu と同様: dyld から YWP の header / slide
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
  // fallback: header + off (TEXT contiguous)
  return (uint64_t)(uintptr_t)g_base + file_off;
}

static bool raw_write(uint64_t addr, const void *bytes, size_t len) {
  // 1) 保護変更なしで直接書く（環境によっては通る）
  @try {
    memcpy((void *)(uintptr_t)addr, bytes, len);
  } @catch (...) {
    return false;
  }
  // verify
  if (memcmp((void *)(uintptr_t)addr, bytes, len) == 0) {
    if (p_icache) p_icache((void *)(uintptr_t)addr, len);
    return true;
  }

  // 2) vm_protect → write → restore
  resolve_apis();
  if (!p_vm_protect) {
    seterr("vm_protect dlsym fail");
    return false;
  }
  vm_address_t page = (vm_address_t)(addr & ~((uint64_t)PAGE_MASK));
  kern_return_t kr = p_vm_protect(mach_task_self(), page, PAGE_SIZE * 2, FALSE,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_EXECUTE);
  if (kr != KERN_SUCCESS) {
    kr = p_vm_protect(mach_task_self(), page, PAGE_SIZE * 2, FALSE, VM_PROT_ALL);
  }
  if (kr != KERN_SUCCESS) {
    char b[48];
    snprintf(b, sizeof(b), "vm_protect %d", (int)kr);
    seterr(b);
    return false;
  }
  memcpy((void *)(uintptr_t)addr, bytes, len);
  p_vm_protect(mach_task_self(), page, PAGE_SIZE * 2, FALSE,
               VM_PROT_READ | VM_PROT_EXECUTE);
  if (p_icache) p_icache((void *)(uintptr_t)addr, len);
  if (memcmp((void *)(uintptr_t)addr, bytes, len) != 0) {
    seterr("verify fail");
    return false;
  }
  return true;
}

bool ywp_init(void) {
  resolve_apis();
  if (g_base) return true;
  if (!find_game_base()) return false;
  seterr("ok");
  return true;
}

bool ywp_write_fileoff(uint64_t file_off, const void *bytes, size_t len) {
  if (!ywp_init()) return false;
  uint64_t addr = fileoff_to_va(file_off);
  if (!addr) { seterr("bad va"); return false; }
  if (g_bak.find(addr) == g_bak.end()) {
    std::vector<uint8_t> old(len);
    memcpy(old.data(), (void *)(uintptr_t)addr, len);
    g_bak[addr] = old;
  }
  if (!raw_write(addr, bytes, len)) return false;
  seterr("write ok");
  return true;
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
  if (!strcmp(name, "onepan")) return patch_hex(ywp::off::HP, "49010A4B", on);
  if (!strcmp(name, "invincible")) return patch_hex(ywp::off::Invincible, "E0031FAA", on);
  if (!strcmp(name, "skill")) return patch_hex(ywp::off::Skill, "E103261E", on);
  if (!strcmp(name, "fever")) return patch_hex(ywp::off::Fever, "E8031F2A", on);
  if (!strcmp(name, "bonus")) return patch_hex(ywp::off::Bonus, "3F00086B", on);
  if (!strcmp(name, "nodrop")) return patch_hex(ywp::off::NoDrop, "00008052", on);
  if (!strcmp(name, "straight")) return patch_hex(ywp::off::Straight, "E203271E", on);
  if (!strcmp(name, "result_skip")) return patch_hex(ywp::off::ResultSkip, "1F040071", on);
  if (!strcmp(name, "speed3")) {
    bool ok = true;
    ok &= patch_hex(ywp::off::SpeedCave + 0x00, "0008611E", on);
    uint32_t w = (0x1E601000u | (0x08u << 13) | 2u);
    uint8_t b[4] = {(uint8_t)w, (uint8_t)(w >> 8), (uint8_t)(w >> 16), (uint8_t)(w >> 24)};
    if (on) ok &= ywp_write_fileoff(ywp::off::SpeedCave + 0x04, b, 4);
    else ok &= restore(ywp::off::SpeedCave + 0x04);
    ok &= patch_hex(ywp::off::SpeedCave + 0x08, "0008621E", on);
    ok &= patch_hex(ywp::off::SpeedCave + 0x0C, "872B1914", on);
    ok &= patch_hex(ywp::off::SpeedJump, "77D4E617", on);
    return ok;
  }
  seterr("unknown");
  return false;
}
