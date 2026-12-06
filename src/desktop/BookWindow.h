#pragma once
#import "Controls.h"

@interface MNBookWindow : NSWindowController
@property(nonatomic, readonly) BOOL hasBook;
- (BOOL)openURL:(NSURL *)url create:(BOOL)create error:(NSError **)error;
- (void)newAccount:(id)sender;
- (void)recordPayment:(id)sender;
- (void)undoEdit:(id)sender;
- (void)redoEdit:(id)sender;
- (void)refreshBook:(id)sender;
@end
