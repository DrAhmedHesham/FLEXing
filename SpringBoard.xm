//
//  SpringBoard.xm
//  FLEXing
//  
//  Created by Tanner Bennett on 2019-11-25
//  Copyright © 2019 Tanner Bennett. All rights reserved.
//

//-------------------------------//
// This file is for iOS 13+ only //
//    Credit:  DGh0st/FLEXall    //
//-------------------------------//

#import "Interfaces.h"

// Status bar long-press activation removed; use the 4-finger long-press instead.

#if TARGET_OS_SIMULATOR
%hook SpringBoard
- (void)applicationDidFinishLaunching:(id)arg {
    %orig;
    [manager performSelector:show];
}
%end
#endif

%ctor {
#if TARGET_OS_SIMULATOR
    %init;
#endif
}
