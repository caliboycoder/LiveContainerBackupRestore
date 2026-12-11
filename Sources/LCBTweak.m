// Entry point. LiveContainer's TweakLoader dlopen()s this dylib from the Tweaks folder into every
// guest app it launches, and into LiveContainer itself with "Load Tweaks to LiveContainer Itself".

#import <Foundation/Foundation.h>

#import "LCBCommon.h"
#import "LCBEnvironment.h"
#import "UI/LCBPresenter.h"

#include <stdlib.h>

__attribute__((constructor)) static void LCBackupInit(void) {
    // A second copy (for example one in the global folder and one in an app's tweak folder)
    // must not install a second set of triggers.
    if (getenv("LCBACKUP_LOADED")) {
        return;
    }
    setenv("LCBACKUP_LOADED", "1", 1);
    @autoreleasepool {
        LCBEnvironment *env = [LCBEnvironment current];
        if (!env.isLiveProcess) {
            LCBLogSetFile([env.workPath stringByAppendingPathComponent:@"log.txt"]);
        }
        LCBLog(@"LCBackup %@ loaded in %@ (LiveContainer %@, team %@, app group %@, multitask window %d)", LCBToolVersion, env.hostName,
               env.lcVersion ?: @"?", env.teamID ?: @"?", env.appGroupPath ? @"yes" : @"no", env.isLiveProcess);
        [LCBPresenter.shared startWithEnvironment:env];
    }
}
