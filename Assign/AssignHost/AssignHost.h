//
//  Assign (GPL-3.0-or-later).
//  Assign's in-process app host. Written for Assign; the general technique (turn an app's
//  executable into a loadable image, sign it with the host's team, dlopen it and call its
//  entry point) was pioneered by LiveContainer (https://github.com/LiveContainer/LiveContainer,
//  AGPL-3.0). No LiveContainer source is included; see the Acknowledgements screen.
//

#ifndef AssignHost_h
#define AssignHost_h

#include <stdbool.h>

/// Converts every arm64 slice of a Mach-O executable into a dylib that can be dlopen'd.
/// Returns 0 on success, or a negative error code.
int AssignHostPatchExecutable(const char *path);

/// Asks SpringBoard to open Assign again, then exits so the pending app starts on the next launch.
void AssignHostRelaunch(void);

#endif
