//
//  AppleCleaner-Bridging-Header.h
//  AppleCleaner
//
//  Use this file to import Objective-C headers for Swift.
//  Modified in the AppleCleaner fork of Pearcleaner (the git history shows the changes).
//

#import <Foundation/Foundation.h>

// CFBundle Private API
#import "CFBundle_Private.h"

// PackageKit Private Framework Headers
#import "PKBOM.h"
#import "PKBundleComponent.h"
#import "PKBundleComponentVersion.h"
#import "PKComponent.h"
#import "PKInstallHistory.h"
#import "PKPackage.h"
#import "PKPackageChecker.h"
#import "PKPackageInfo.h"
#import "PKProductInfo.h"
#import "PKReceipt.h"
