#include "OrbeHostPosix.h"

#include <fcntl.h>
#include <sys/mman.h>

int orbe_shared_memory_open(const char *name) { return shm_open(name, O_RDONLY); }
