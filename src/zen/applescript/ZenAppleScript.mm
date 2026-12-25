/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */

#import <Carbon/Carbon.h>
#import <Cocoa/Cocoa.h>

#include "mozilla/MacStringHelpers.h"
#include "nsCOMPtr.h"
#include "nsIZenAppleScriptDelegate.h"
#include "nsServiceManagerUtils.h"
#include "nsString.h"

// This must be the last include so try/catch stay undefined for Obj-C++.
#include "nsObjCExceptions.h"

namespace {

NSString* ToNSString(const nsAString& aStr) {
  return mozilla::XPCOMStringToNSString(aStr);
}

nsAutoString ToNsString(NSString* aStr) {
  nsAutoString result;
  mozilla::CopyNSStringToXPCOMString(aStr, result);
  return result;
}

already_AddRefed<nsIZenAppleScriptDelegate> GetDelegate() {
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate =
      do_GetService("@mozilla.org/zen/applescript-delegate;1");
  return delegate.forget();
}

id ParseJSONObject(const nsAString& aJson) {
  if (aJson.IsEmpty()) {
    return nil;
  }
  NSData* data = [ToNSString(aJson) dataUsingEncoding:NSUTF8StringEncoding];
  if (!data) {
    return nil;
  }
  id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  return (parsed == [NSNull null]) ? nil : parsed;
}

NSDictionary* ParseJSONDict(const nsAString& aJson) {
  id obj = ParseJSONObject(aJson);
  return [obj isKindOfClass:[NSDictionary class]] ? obj : nil;
}

NSArray* ParseJSONArray(const nsAString& aJson) {
  id obj = ParseJSONObject(aJson);
  return [obj isKindOfClass:[NSArray class]] ? obj : nil;
}

NSString* StringValue(NSDictionary* aDict, NSString* aKey) {
  id val = aDict[aKey];
  return [val isKindOfClass:[NSString class]] ? val : @"";
}

BOOL BoolValue(NSDictionary* aDict, NSString* aKey) {
  id val = aDict[aKey];
  return [val isKindOfClass:[NSNumber class]] ? [val boolValue] : NO;
}

NSInteger IntValue(NSDictionary* aDict, NSString* aKey) {
  id val = aDict[aKey];
  return [val isKindOfClass:[NSNumber class]] ? [val integerValue] : 0;
}

void SetScriptError(OSStatus aCode, NSString* aMessage) {
  NSScriptCommand* command = [NSScriptCommand currentCommand];
  if (command) {
    command.scriptErrorNumber = aCode;
    command.scriptErrorString = aMessage;
  }
}

void ReplaceStringIvar(NSString** aIvar, NSString* aValue) {
  if (*aIvar != aValue) {
    NSString* copy = [aValue copy];
    [*aIvar release];
    *aIvar = copy;
  }
}

NSScriptClassDescription* ScriptClassDescriptionForClass(Class aClass) {
  NSClassDescription* desc =
      [NSScriptClassDescription classDescriptionForClass:aClass];
  return [desc isKindOfClass:[NSScriptClassDescription class]]
             ? (NSScriptClassDescription*)desc
             : nil;
}

int32_t ClampIndex(NSUInteger aIndex) {
  return aIndex > static_cast<NSUInteger>(INT32_MAX)
             ? INT32_MAX
             : static_cast<int32_t>(aIndex);
}

}  // namespace

@interface ZenScriptTab : NSObject {
 @private
  NSString* mWindowID;
  NSString* mTabID;
  NSString* mPendingURL;
}
- (instancetype)initWithWindowID:(NSString*)aWindowID tabID:(NSString*)aTabID;
- (void)assignWindowID:(NSString*)aWindowID tabID:(NSString*)aTabID;
- (NSString*)pendingURL;
- (NSString*)uniqueID;
- (NSString*)title;
- (NSString*)URL;
- (void)setURL:(NSString*)aURL;
- (BOOL)isLoading;
- (BOOL)isPinned;
- (NSString*)spaceID;
- (id)handleCloseScriptCommand:(NSScriptCommand*)aCommand;
- (id)handleReloadScriptCommand:(NSScriptCommand*)aCommand;
- (id)handleSelectScriptCommand:(NSScriptCommand*)aCommand;
@end

@interface ZenScriptSpace : NSObject {
 @private
  NSString* mWindowID;
  NSString* mSpaceID;
}
- (instancetype)initWithWindowID:(NSString*)aWindowID
                         spaceID:(NSString*)aSpaceID;
- (NSString*)uniqueID;
- (NSString*)title;
- (BOOL)isActive;
- (NSArray<ZenScriptTab*>*)tabs;
- (ZenScriptTab*)valueInTabsWithUniqueID:(NSString*)aUniqueID;
- (void)insertInTabs:(ZenScriptTab*)aTab;
- (void)insertObject:(ZenScriptTab*)aTab inTabsAtIndex:(NSUInteger)aIndex;
- (void)removeObjectFromTabsAtIndex:(NSUInteger)aIndex;
- (id)handleSelectScriptCommand:(NSScriptCommand*)aCommand;
@end

@interface ZenScriptWindow : NSObject {
 @private
  NSString* mWindowID;
  NSString* mPendingMode;
}
- (instancetype)initWithWindowID:(NSString*)aWindowID;
- (void)assignWindowID:(NSString*)aWindowID;
- (NSString*)pendingMode;
- (NSString*)uniqueID;
- (NSString*)title;
- (NSInteger)orderedIndex;
- (NSString*)mode;
- (void)setMode:(NSString*)aMode;
- (BOOL)isVisible;
- (BOOL)isMiniaturized;
- (void)setIsMiniaturized:(BOOL)aMinimized;
- (NSArray<ZenScriptTab*>*)tabs;
- (ZenScriptTab*)valueInTabsWithUniqueID:(NSString*)aUniqueID;
- (void)insertInTabs:(ZenScriptTab*)aTab;
- (void)insertObject:(ZenScriptTab*)aTab inTabsAtIndex:(NSUInteger)aIndex;
- (void)removeObjectFromTabsAtIndex:(NSUInteger)aIndex;
- (ZenScriptTab*)activeTab;
- (NSInteger)activeTabIndex;
- (void)setActiveTabIndex:(NSInteger)aIndex;
- (NSArray<ZenScriptSpace*>*)spaces;
- (ZenScriptSpace*)valueInSpacesWithUniqueID:(NSString*)aUniqueID;
- (ZenScriptSpace*)activeSpace;
- (id)handleCloseScriptCommand:(NSScriptCommand*)aCommand;
@end

static NSDictionary* FetchWindowDict(NSString* aWindowID,
                                     NSInteger* aOutIndex) {
  if (!aWindowID) {
    return nil;
  }
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  if (!delegate) {
    return nil;
  }
  nsAutoString json;
  if (NS_FAILED(delegate->GetWindowsJSON(json))) {
    return nil;
  }
  NSArray* windows = ParseJSONArray(json);
  for (NSUInteger i = 0; i < windows.count; ++i) {
    id entry = windows[i];
    if ([entry isKindOfClass:[NSDictionary class]] &&
        [StringValue(entry, @"id") isEqualToString:aWindowID]) {
      if (aOutIndex) {
        *aOutIndex = static_cast<NSInteger>(i + 1);
      }
      return entry;
    }
  }
  return nil;
}

static NSDictionary* FetchTabDict(NSString* aWindowID, NSString* aTabID) {
  if (!aWindowID || !aTabID) {
    return nil;
  }
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  if (!delegate) {
    return nil;
  }
  nsAutoString json;
  if (NS_FAILED(delegate->GetTabJSON(ToNsString(aWindowID), ToNsString(aTabID),
                                     json))) {
    return nil;
  }
  return ParseJSONDict(json);
}

static NSDictionary* FetchSpaceDict(NSString* aWindowID, NSString* aSpaceID) {
  if (!aWindowID || !aSpaceID) {
    return nil;
  }
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  if (!delegate) {
    return nil;
  }
  nsAutoString json;
  if (NS_FAILED(delegate->GetWindowSpacesJSON(ToNsString(aWindowID), json))) {
    return nil;
  }
  NSArray* spaces = ParseJSONArray(json);
  for (id entry in spaces) {
    if ([entry isKindOfClass:[NSDictionary class]] &&
        [StringValue(entry, @"id") isEqualToString:aSpaceID]) {
      return entry;
    }
  }
  return nil;
}

static void InsertTab(NSString* aWindowID, NSString* aSpaceID,
                      ZenScriptTab* aTab, int32_t aIndex) {
  if (!aWindowID || !aTab) {
    return;
  }
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  if (!delegate) {
    SetScriptError(errAEEventFailed, @"Scripting delegate is unavailable.");
    return;
  }
  NSString* url = [aTab pendingURL] ?: @"";
  nsAutoString newTabID;
  if (NS_FAILED(delegate->CreateTab(ToNsString(aWindowID), ToNsString(url),
                                    ToNsString(aSpaceID), aIndex, newTabID)) ||
      newTabID.IsEmpty()) {
    SetScriptError(errAEEventFailed,
                   @"Unable to create tab (check URL scheme and target).");
    return;
  }
  [aTab assignWindowID:aWindowID tabID:ToNSString(newTabID)];
}

@implementation ZenScriptTab

- (instancetype)initWithWindowID:(NSString*)aWindowID tabID:(NSString*)aTabID {
  self = [super init];
  if (self) {
    mWindowID = [aWindowID copy];
    mTabID = [aTabID copy];
    mPendingURL = nil;
  }
  return self;
}

- (void)dealloc {
  [mWindowID release];
  [mTabID release];
  [mPendingURL release];
  [super dealloc];
}

- (BOOL)isEqual:(id)aOther {
  if (aOther == self) {
    return YES;
  }
  if (![aOther isKindOfClass:[ZenScriptTab class]]) {
    return NO;
  }
  ZenScriptTab* other = (ZenScriptTab*)aOther;
  if (!mWindowID || !mTabID || !other->mWindowID || !other->mTabID) {
    return NO;
  }
  return [mWindowID isEqualToString:other->mWindowID] &&
         [mTabID isEqualToString:other->mTabID];
}

- (NSUInteger)hash {
  return (mWindowID && mTabID) ? ([mWindowID hash] ^ [mTabID hash])
                               : [super hash];
}

- (void)assignWindowID:(NSString*)aWindowID tabID:(NSString*)aTabID {
  ReplaceStringIvar(&mWindowID, aWindowID);
  ReplaceStringIvar(&mTabID, aTabID);
  ReplaceStringIvar(&mPendingURL, nil);
}

- (NSString*)pendingURL {
  return mPendingURL;
}

- (NSString*)uniqueID {
  return mTabID ?: @"";
}

- (NSString*)title {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  NSDictionary* info = FetchTabDict(mWindowID, mTabID);
  return info ? StringValue(info, @"title") : @"";
  NS_OBJC_END_TRY_BLOCK_RETURN(@"");
}

- (NSString*)URL {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  if (!mTabID) {
    return mPendingURL ?: @"";
  }
  NSDictionary* info = FetchTabDict(mWindowID, mTabID);
  return info ? StringValue(info, @"url") : @"";
  NS_OBJC_END_TRY_BLOCK_RETURN(@"");
}

- (void)setURL:(NSString*)aURL {
  NS_OBJC_BEGIN_TRY_IGNORE_BLOCK;
  if (!mWindowID || !mTabID) {
    ReplaceStringIvar(&mPendingURL, aURL);
    return;
  }
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  bool ok = false;
  if (!delegate ||
      NS_FAILED(delegate->SetTabURL(ToNsString(mWindowID), ToNsString(mTabID),
                                    ToNsString(aURL), &ok)) ||
      !ok) {
    SetScriptError(errAEEventFailed,
                   @"URL could not be loaded (only http, https, about:blank, "
                   @"and about:newtab are allowed).");
  }
  NS_OBJC_END_TRY_IGNORE_BLOCK;
}

- (BOOL)isLoading {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  NSDictionary* info = FetchTabDict(mWindowID, mTabID);
  return info ? BoolValue(info, @"loading") : NO;
  NS_OBJC_END_TRY_BLOCK_RETURN(NO);
}

- (BOOL)isPinned {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  NSDictionary* info = FetchTabDict(mWindowID, mTabID);
  return info ? BoolValue(info, @"pinned") : NO;
  NS_OBJC_END_TRY_BLOCK_RETURN(NO);
}

- (NSString*)spaceID {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  NSDictionary* info = FetchTabDict(mWindowID, mTabID);
  return info ? StringValue(info, @"spaceId") : @"";
  NS_OBJC_END_TRY_BLOCK_RETURN(@"");
}

- (NSScriptObjectSpecifier*)objectSpecifier {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  if (!mWindowID || !mTabID) {
    return nil;
  }
  ZenScriptWindow* win =
      [[[ZenScriptWindow alloc] initWithWindowID:mWindowID] autorelease];
  NSScriptObjectSpecifier* containerSpec = [win objectSpecifier];
  NSScriptClassDescription* containerDesc =
      ScriptClassDescriptionForClass([ZenScriptWindow class]);
  if (!containerSpec || !containerDesc) {
    return nil;
  }
  return [[[NSUniqueIDSpecifier alloc]
      initWithContainerClassDescription:containerDesc
                     containerSpecifier:containerSpec
                                    key:@"tabs"
                               uniqueID:mTabID] autorelease];
  NS_OBJC_END_TRY_BLOCK_RETURN(nil);
}

- (id)handleCloseScriptCommand:(NSScriptCommand*)aCommand {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  bool ok = false;
  if (!delegate || !mWindowID || !mTabID ||
      NS_FAILED(
          delegate->CloseTab(ToNsString(mWindowID), ToNsString(mTabID), &ok)) ||
      !ok) {
    SetScriptError(errAEEventFailed, @"Unable to close tab.");
  }
  return nil;
  NS_OBJC_END_TRY_BLOCK_RETURN(nil);
}

- (id)handleReloadScriptCommand:(NSScriptCommand*)aCommand {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  bool ok = false;
  if (!delegate || !mWindowID || !mTabID ||
      NS_FAILED(delegate->ReloadTab(ToNsString(mWindowID), ToNsString(mTabID),
                                    &ok)) ||
      !ok) {
    SetScriptError(errAEEventFailed, @"Unable to reload tab.");
  }
  return nil;
  NS_OBJC_END_TRY_BLOCK_RETURN(nil);
}

- (id)handleSelectScriptCommand:(NSScriptCommand*)aCommand {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  bool ok = false;
  if (!delegate || !mWindowID || !mTabID ||
      NS_FAILED(delegate->SelectTab(ToNsString(mWindowID), ToNsString(mTabID),
                                    &ok)) ||
      !ok) {
    SetScriptError(errAEEventFailed, @"Unable to select tab.");
  }
  return nil;
  NS_OBJC_END_TRY_BLOCK_RETURN(nil);
}

@end

@implementation ZenScriptSpace

- (instancetype)initWithWindowID:(NSString*)aWindowID
                         spaceID:(NSString*)aSpaceID {
  self = [super init];
  if (self) {
    mWindowID = [aWindowID copy];
    mSpaceID = [aSpaceID copy];
  }
  return self;
}

- (void)dealloc {
  [mWindowID release];
  [mSpaceID release];
  [super dealloc];
}

- (BOOL)isEqual:(id)aOther {
  if (aOther == self) {
    return YES;
  }
  if (![aOther isKindOfClass:[ZenScriptSpace class]]) {
    return NO;
  }
  ZenScriptSpace* other = (ZenScriptSpace*)aOther;
  if (!mWindowID || !mSpaceID || !other->mWindowID || !other->mSpaceID) {
    return NO;
  }
  return [mWindowID isEqualToString:other->mWindowID] &&
         [mSpaceID isEqualToString:other->mSpaceID];
}

- (NSUInteger)hash {
  return (mWindowID && mSpaceID) ? ([mWindowID hash] ^ [mSpaceID hash])
                                 : [super hash];
}

- (NSString*)uniqueID {
  return mSpaceID ?: @"";
}

- (NSString*)title {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  NSDictionary* info = FetchSpaceDict(mWindowID, mSpaceID);
  return info ? StringValue(info, @"title") : @"";
  NS_OBJC_END_TRY_BLOCK_RETURN(@"");
}

- (BOOL)isActive {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  NSDictionary* info = FetchSpaceDict(mWindowID, mSpaceID);
  return info ? BoolValue(info, @"active") : NO;
  NS_OBJC_END_TRY_BLOCK_RETURN(NO);
}

- (NSArray<ZenScriptTab*>*)tabs {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  if (!delegate || !mWindowID || !mSpaceID) {
    return @[];
  }
  nsAutoString json;
  if (NS_FAILED(delegate->GetWindowTabsJSON(ToNsString(mWindowID),
                                            ToNsString(mSpaceID), json))) {
    return @[];
  }
  NSArray* entries = ParseJSONArray(json);
  NSMutableArray<ZenScriptTab*>* result =
      [NSMutableArray arrayWithCapacity:entries.count];
  for (id entry in entries) {
    if ([entry isKindOfClass:[NSDictionary class]]) {
      NSString* tabID = StringValue(entry, @"id");
      if (tabID.length) {
        ZenScriptTab* tab =
            [[[ZenScriptTab alloc] initWithWindowID:mWindowID
                                              tabID:tabID] autorelease];
        [result addObject:tab];
      }
    }
  }
  return result;
  NS_OBJC_END_TRY_BLOCK_RETURN(@[]);
}

- (ZenScriptTab*)valueInTabsWithUniqueID:(NSString*)aUniqueID {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  NSDictionary* info = FetchTabDict(mWindowID, aUniqueID);
  if (!info || ![StringValue(info, @"spaceId") isEqualToString:mSpaceID]) {
    return nil;
  }
  return [[[ZenScriptTab alloc] initWithWindowID:mWindowID
                                           tabID:aUniqueID] autorelease];
  NS_OBJC_END_TRY_BLOCK_RETURN(nil);
}

- (void)insertInTabs:(ZenScriptTab*)aTab {
  NS_OBJC_BEGIN_TRY_IGNORE_BLOCK;
  InsertTab(mWindowID, mSpaceID, aTab, -1);
  NS_OBJC_END_TRY_IGNORE_BLOCK;
}

- (void)insertObject:(ZenScriptTab*)aTab inTabsAtIndex:(NSUInteger)aIndex {
  NS_OBJC_BEGIN_TRY_IGNORE_BLOCK;
  InsertTab(mWindowID, mSpaceID, aTab, ClampIndex(aIndex));
  NS_OBJC_END_TRY_IGNORE_BLOCK;
}

- (void)removeObjectFromTabsAtIndex:(NSUInteger)aIndex {
  NS_OBJC_BEGIN_TRY_IGNORE_BLOCK;
  NSArray<ZenScriptTab*>* spaceTabs = [self tabs];
  if (aIndex >= spaceTabs.count) {
    SetScriptError(errAEEventFailed, @"Tab index out of range.");
    return;
  }
  [spaceTabs[aIndex] handleCloseScriptCommand:nil];
  NS_OBJC_END_TRY_IGNORE_BLOCK;
}

- (NSScriptObjectSpecifier*)objectSpecifier {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  if (!mWindowID || !mSpaceID) {
    return nil;
  }
  ZenScriptWindow* win =
      [[[ZenScriptWindow alloc] initWithWindowID:mWindowID] autorelease];
  NSScriptObjectSpecifier* containerSpec = [win objectSpecifier];
  NSScriptClassDescription* containerDesc =
      ScriptClassDescriptionForClass([ZenScriptWindow class]);
  if (!containerSpec || !containerDesc) {
    return nil;
  }
  return [[[NSUniqueIDSpecifier alloc]
      initWithContainerClassDescription:containerDesc
                     containerSpecifier:containerSpec
                                    key:@"spaces"
                               uniqueID:mSpaceID] autorelease];
  NS_OBJC_END_TRY_BLOCK_RETURN(nil);
}

- (id)handleSelectScriptCommand:(NSScriptCommand*)aCommand {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  bool ok = false;
  if (!delegate || !mWindowID || !mSpaceID ||
      NS_FAILED(delegate->SelectSpace(ToNsString(mWindowID),
                                      ToNsString(mSpaceID), &ok)) ||
      !ok) {
    SetScriptError(errAEEventFailed, @"Unable to select space.");
  }
  return nil;
  NS_OBJC_END_TRY_BLOCK_RETURN(nil);
}

@end

@implementation ZenScriptWindow

- (instancetype)initWithWindowID:(NSString*)aWindowID {
  self = [super init];
  if (self) {
    mWindowID = [aWindowID copy];
    mPendingMode = nil;
  }
  return self;
}

- (void)dealloc {
  [mWindowID release];
  [mPendingMode release];
  [super dealloc];
}

- (BOOL)isEqual:(id)aOther {
  if (aOther == self) {
    return YES;
  }
  if (![aOther isKindOfClass:[ZenScriptWindow class]]) {
    return NO;
  }
  ZenScriptWindow* other = (ZenScriptWindow*)aOther;
  if (!mWindowID || !other->mWindowID) {
    return NO;
  }
  return [mWindowID isEqualToString:other->mWindowID];
}

- (NSUInteger)hash {
  return mWindowID ? [mWindowID hash] : [super hash];
}

- (void)assignWindowID:(NSString*)aWindowID {
  ReplaceStringIvar(&mWindowID, aWindowID);
  ReplaceStringIvar(&mPendingMode, nil);
}

- (NSString*)pendingMode {
  return mPendingMode;
}

- (NSString*)uniqueID {
  return mWindowID ?: @"";
}

- (NSString*)title {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  NSDictionary* info = FetchWindowDict(mWindowID, nullptr);
  return info ? StringValue(info, @"title") : @"";
  NS_OBJC_END_TRY_BLOCK_RETURN(@"");
}

- (NSInteger)orderedIndex {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  NSInteger index = 0;
  FetchWindowDict(mWindowID, &index);
  return index;
  NS_OBJC_END_TRY_BLOCK_RETURN(0);
}

- (NSString*)mode {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  if (!mWindowID) {
    return mPendingMode ?: @"normal";
  }
  NSDictionary* info = FetchWindowDict(mWindowID, nullptr);
  return info ? StringValue(info, @"mode") : @"normal";
  NS_OBJC_END_TRY_BLOCK_RETURN(@"normal");
}

- (void)setMode:(NSString*)aMode {
  NS_OBJC_BEGIN_TRY_IGNORE_BLOCK;
  if (!mWindowID) {
    NSString* lower = [aMode lowercaseString];
    if ([lower isEqualToString:@"normal"] ||
        [lower isEqualToString:@"private"]) {
      ReplaceStringIvar(&mPendingMode, lower);
    } else {
      SetScriptError(errAEEventFailed,
                     @"Window mode must be \"normal\" or \"private\".");
    }
    return;
  }
  SetScriptError(errAEEventNotPermitted,
                 @"Window mode can only be set when creating a new window.");
  NS_OBJC_END_TRY_IGNORE_BLOCK;
}

- (BOOL)isVisible {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  NSDictionary* info = FetchWindowDict(mWindowID, nullptr);
  return info ? BoolValue(info, @"visible") : NO;
  NS_OBJC_END_TRY_BLOCK_RETURN(NO);
}

- (BOOL)isMiniaturized {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  NSDictionary* info = FetchWindowDict(mWindowID, nullptr);
  return info ? BoolValue(info, @"minimized") : NO;
  NS_OBJC_END_TRY_BLOCK_RETURN(NO);
}

- (void)setIsMiniaturized:(BOOL)aMinimized {
  NS_OBJC_BEGIN_TRY_IGNORE_BLOCK;
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  bool ok = false;
  if (!delegate || !mWindowID ||
      NS_FAILED(delegate->SetWindowMinimized(ToNsString(mWindowID),
                                             aMinimized != NO, &ok)) ||
      !ok) {
    SetScriptError(errAEEventFailed,
                   @"Unable to update window minimized state.");
  }
  NS_OBJC_END_TRY_IGNORE_BLOCK;
}

- (NSArray<ZenScriptTab*>*)tabs {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  if (!delegate || !mWindowID) {
    return @[];
  }
  nsAutoString json;
  if (NS_FAILED(delegate->GetWindowTabsJSON(ToNsString(mWindowID),
                                            EmptyString(), json))) {
    return @[];
  }
  NSArray* entries = ParseJSONArray(json);
  NSMutableArray<ZenScriptTab*>* result =
      [NSMutableArray arrayWithCapacity:entries.count];
  for (id entry in entries) {
    if ([entry isKindOfClass:[NSDictionary class]]) {
      NSString* tabID = StringValue(entry, @"id");
      if (tabID.length) {
        ZenScriptTab* tab =
            [[[ZenScriptTab alloc] initWithWindowID:mWindowID
                                              tabID:tabID] autorelease];
        [result addObject:tab];
      }
    }
  }
  return result;
  NS_OBJC_END_TRY_BLOCK_RETURN(@[]);
}

- (ZenScriptTab*)valueInTabsWithUniqueID:(NSString*)aUniqueID {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  NSDictionary* info = FetchTabDict(mWindowID, aUniqueID);
  if (!info) {
    return nil;
  }
  return [[[ZenScriptTab alloc] initWithWindowID:mWindowID
                                           tabID:aUniqueID] autorelease];
  NS_OBJC_END_TRY_BLOCK_RETURN(nil);
}

- (void)insertInTabs:(ZenScriptTab*)aTab {
  NS_OBJC_BEGIN_TRY_IGNORE_BLOCK;
  InsertTab(mWindowID, @"", aTab, -1);
  NS_OBJC_END_TRY_IGNORE_BLOCK;
}

- (void)insertObject:(ZenScriptTab*)aTab inTabsAtIndex:(NSUInteger)aIndex {
  NS_OBJC_BEGIN_TRY_IGNORE_BLOCK;
  InsertTab(mWindowID, @"", aTab, ClampIndex(aIndex));
  NS_OBJC_END_TRY_IGNORE_BLOCK;
}

- (void)removeObjectFromTabsAtIndex:(NSUInteger)aIndex {
  NS_OBJC_BEGIN_TRY_IGNORE_BLOCK;
  NSArray<ZenScriptTab*>* allTabs = [self tabs];
  if (aIndex >= allTabs.count) {
    SetScriptError(errAEEventFailed, @"Tab index out of range.");
    return;
  }
  [allTabs[aIndex] handleCloseScriptCommand:nil];
  NS_OBJC_END_TRY_IGNORE_BLOCK;
}

- (ZenScriptTab*)activeTab {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  if (!delegate || !mWindowID) {
    return nil;
  }
  nsAutoString json;
  if (NS_FAILED(delegate->GetActiveTabJSON(ToNsString(mWindowID), json))) {
    return nil;
  }
  NSDictionary* info = ParseJSONDict(json);
  NSString* tabID = info ? StringValue(info, @"id") : @"";
  if (!tabID.length) {
    return nil;
  }
  return [[[ZenScriptTab alloc] initWithWindowID:mWindowID
                                           tabID:tabID] autorelease];
  NS_OBJC_END_TRY_BLOCK_RETURN(nil);
}

- (NSInteger)activeTabIndex {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  NSDictionary* info = FetchWindowDict(mWindowID, nullptr);
  return info ? IntValue(info, @"activeTabIndex") : 0;
  NS_OBJC_END_TRY_BLOCK_RETURN(0);
}

- (void)setActiveTabIndex:(NSInteger)aIndex {
  NS_OBJC_BEGIN_TRY_IGNORE_BLOCK;
  if (aIndex < 1 || aIndex > INT32_MAX) {
    SetScriptError(errAEEventFailed, @"Tab index out of range.");
    return;
  }
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  bool ok = false;
  if (!delegate || !mWindowID ||
      NS_FAILED(delegate->SelectTabAtIndex(
          ToNsString(mWindowID), static_cast<int32_t>(aIndex), &ok)) ||
      !ok) {
    SetScriptError(errAEEventFailed, @"Tab index out of range.");
  }
  NS_OBJC_END_TRY_IGNORE_BLOCK;
}

- (NSArray<ZenScriptSpace*>*)spaces {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  if (!delegate || !mWindowID) {
    return @[];
  }
  nsAutoString json;
  if (NS_FAILED(delegate->GetWindowSpacesJSON(ToNsString(mWindowID), json))) {
    return @[];
  }
  NSArray* entries = ParseJSONArray(json);
  NSMutableArray<ZenScriptSpace*>* result =
      [NSMutableArray arrayWithCapacity:entries.count];
  for (id entry in entries) {
    if ([entry isKindOfClass:[NSDictionary class]]) {
      NSString* spaceID = StringValue(entry, @"id");
      if (spaceID.length) {
        ZenScriptSpace* space =
            [[[ZenScriptSpace alloc] initWithWindowID:mWindowID
                                              spaceID:spaceID] autorelease];
        [result addObject:space];
      }
    }
  }
  return result;
  NS_OBJC_END_TRY_BLOCK_RETURN(@[]);
}

- (ZenScriptSpace*)valueInSpacesWithUniqueID:(NSString*)aUniqueID {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  NSDictionary* info = FetchSpaceDict(mWindowID, aUniqueID);
  if (!info) {
    return nil;
  }
  return [[[ZenScriptSpace alloc] initWithWindowID:mWindowID
                                           spaceID:aUniqueID] autorelease];
  NS_OBJC_END_TRY_BLOCK_RETURN(nil);
}

- (ZenScriptSpace*)activeSpace {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  if (!delegate || !mWindowID) {
    return nil;
  }
  nsAutoString json;
  if (NS_FAILED(delegate->GetActiveSpaceJSON(ToNsString(mWindowID), json))) {
    return nil;
  }
  NSDictionary* info = ParseJSONDict(json);
  NSString* spaceID = info ? StringValue(info, @"id") : @"";
  if (!spaceID.length) {
    return nil;
  }
  return [[[ZenScriptSpace alloc] initWithWindowID:mWindowID
                                           spaceID:spaceID] autorelease];
  NS_OBJC_END_TRY_BLOCK_RETURN(nil);
}

- (NSScriptObjectSpecifier*)objectSpecifier {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  if (!mWindowID) {
    return nil;
  }
  NSScriptClassDescription* appDesc =
      ScriptClassDescriptionForClass([NSApplication class]);
  if (!appDesc) {
    return nil;
  }
  return [[[NSUniqueIDSpecifier alloc]
      initWithContainerClassDescription:appDesc
                     containerSpecifier:nil
                                    key:@"zenScriptWindows"
                               uniqueID:mWindowID] autorelease];
  NS_OBJC_END_TRY_BLOCK_RETURN(nil);
}

- (id)handleCloseScriptCommand:(NSScriptCommand*)aCommand {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  bool ok = false;
  if (!delegate || !mWindowID ||
      NS_FAILED(delegate->CloseWindow(ToNsString(mWindowID), &ok)) || !ok) {
    SetScriptError(errAEEventFailed, @"Unable to close window.");
  }
  return nil;
  NS_OBJC_END_TRY_BLOCK_RETURN(nil);
}

@end

@interface NSApplication (ZenAppleScript)
- (NSArray<ZenScriptWindow*>*)zenScriptWindows;
- (ZenScriptWindow*)valueInZenScriptWindowsWithUniqueID:(NSString*)aUniqueID;
- (void)insertInZenScriptWindows:(ZenScriptWindow*)aWindow;
- (void)insertObject:(ZenScriptWindow*)aWindow
    inZenScriptWindowsAtIndex:(NSUInteger)aIndex;
- (void)removeObjectFromZenScriptWindowsAtIndex:(NSUInteger)aIndex;
@end

@implementation NSApplication (ZenAppleScript)

- (NSArray<ZenScriptWindow*>*)zenScriptWindows {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  if (!delegate) {
    return @[];
  }
  nsAutoString json;
  if (NS_FAILED(delegate->GetWindowsJSON(json))) {
    return @[];
  }
  NSArray* entries = ParseJSONArray(json);
  NSMutableArray<ZenScriptWindow*>* result =
      [NSMutableArray arrayWithCapacity:entries.count];
  for (id entry in entries) {
    if ([entry isKindOfClass:[NSDictionary class]]) {
      NSString* winID = StringValue(entry, @"id");
      if (winID.length) {
        ZenScriptWindow* win =
            [[[ZenScriptWindow alloc] initWithWindowID:winID] autorelease];
        [result addObject:win];
      }
    }
  }
  return result;
  NS_OBJC_END_TRY_BLOCK_RETURN(@[]);
}

- (ZenScriptWindow*)valueInZenScriptWindowsWithUniqueID:(NSString*)aUniqueID {
  NS_OBJC_BEGIN_TRY_BLOCK_RETURN;
  if (!FetchWindowDict(aUniqueID, nullptr)) {
    return nil;
  }
  return [[[ZenScriptWindow alloc] initWithWindowID:aUniqueID] autorelease];
  NS_OBJC_END_TRY_BLOCK_RETURN(nil);
}

- (void)insertInZenScriptWindows:(ZenScriptWindow*)aWindow {
  NS_OBJC_BEGIN_TRY_IGNORE_BLOCK;
  NSScriptCommand* command = [NSScriptCommand currentCommand];
  if (command && command.scriptErrorNumber != noErr) {
    return;
  }
  nsCOMPtr<nsIZenAppleScriptDelegate> delegate = GetDelegate();
  if (!delegate || !aWindow) {
    SetScriptError(errAEEventFailed, @"Scripting delegate is unavailable.");
    return;
  }
  bool isPrivate = [[aWindow pendingMode] isEqualToString:@"private"];
  nsAutoString newWindowID;
  if (NS_FAILED(delegate->CreateWindow(isPrivate, newWindowID)) ||
      newWindowID.IsEmpty()) {
    SetScriptError(errAEEventFailed, @"Unable to create window.");
    return;
  }
  [aWindow assignWindowID:ToNSString(newWindowID)];
  NS_OBJC_END_TRY_IGNORE_BLOCK;
}

- (void)insertObject:(ZenScriptWindow*)aWindow
    inZenScriptWindowsAtIndex:(NSUInteger)aIndex {
  NS_OBJC_BEGIN_TRY_IGNORE_BLOCK;
  [self insertInZenScriptWindows:aWindow];
  NS_OBJC_END_TRY_IGNORE_BLOCK;
}

- (void)removeObjectFromZenScriptWindowsAtIndex:(NSUInteger)aIndex {
  NS_OBJC_BEGIN_TRY_IGNORE_BLOCK;
  NSArray<ZenScriptWindow*>* allWindows = [self zenScriptWindows];
  if (aIndex >= allWindows.count) {
    SetScriptError(errAEEventFailed, @"Window index out of range.");
    return;
  }
  [allWindows[aIndex] handleCloseScriptCommand:nil];
  NS_OBJC_END_TRY_IGNORE_BLOCK;
}

@end
