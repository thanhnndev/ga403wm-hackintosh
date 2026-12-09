// SPDX-License-Identifier: BSD-3-Clause-Clear
#include <mach/mach_types.h>
extern kern_return_t _start(kmod_info_t *info, void *data);
extern kern_return_t _stop(kmod_info_t *info, void *data);
__attribute__((visibility("default")))
KMOD_EXPLICIT_DECL(com.thanhnndev.GoldenGateTrace, "0.1.0", _start, _stop)
__private_extern__ kmod_start_func_t *_realmain = 0;
__private_extern__ kmod_stop_func_t *_antimain = 0;
__private_extern__ int _kext_apple_cc = __APPLE_CC__;
