// Entry point. LiveContainer's TweakLoader dlopen()s this dylib from the Tweaks folder into every
// guest app it launches, and into LiveContainer itself with "Load Tweaks to LiveContainer Itself".

#import <Foundation/Foundation.h>

#import "LCBCommon.h"
#import "LCBEnvironment.h"
#import "LCBOperations.h"
#import "LCBSigning.h"
#import "UI/LCBPresenter.h"

#include <stdlib.h>

__attribute__((constructor)) static void LiveContainerBackupRestoreInit(void) {
    // A second copy (for example one in the global folder and one in an app's tweak folder)
    // must not install a second set of triggers.
    if (getenv("LIVECONTAINERBACKUPRESTORE_LOADED")) {
        return;
    }
    setenv("LIVECONTAINERBACKUPRESTORE_LOADED", "1", 1);
    @autoreleasepool {
        LCBEnvironment *env = [LCBEnvironment current];
        [LCBOperations migrateLegacyWorkFolderInEnvironment:env];
        if (!env.isLiveProcess) {
            LCBLogSetFile([env.workPath stringByAppendingPathComponent:@"log.txt"]);
        }
        LCBLog(@"LiveContainerBackupRestore %@ loaded in %@ (LiveContainer %@, team %@, app group %@, multitask window %d)", LCBToolVersion, env.hostName,
               env.lcVersion ?: @"?", env.teamID ?: @"?", env.appGroupPath ? @"yes" : @"no", env.isLiveProcess);
        if (env.dylibPath) {
            NSString *reason = nil;
            BOOL loadable = [LCBSigning isLoadable:env.dylibPath message:&reason];
            LCBLog(@"dylib signature: %@ (signer available: %d)", loadable ? @"valid" : reason, [LCBSigning canSign]);
        }
        [LCBPresenter.shared startWithEnvironment:env];
    }
}
