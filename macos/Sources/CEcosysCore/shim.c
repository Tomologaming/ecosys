#include "ecosys_core.h"

/* SwiftPM requires at least one C source file for a C target. The real
 * implementation is linked from libecosys_core.a built from core/. */
int ecosys_macos_core_shim_version(void) {
    return 1;
}
