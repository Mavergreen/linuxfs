/* Only the separately built test scout reads fault injection controls. */
#ifndef BTRFS_FILE_FAULTS_H
#define BTRFS_FILE_FAULTS_H
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static inline bool scout_fault(const char *name)
{
#ifdef LINUXFS_BTRFS_TEST_FAULTS
    const char *fault = getenv("BTRFS_SCOUT_FAULT");
    if (fault && strcmp(name, fault) == 0) {
        fprintf(stderr, "fault reached: %s\n", name);
        return true;
    }
#else
    (void)name;
#endif
    return false;
}
#endif
