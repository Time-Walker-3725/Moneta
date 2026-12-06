// Private AppKit components shared by the book window and its edit sheets.
#pragma once

#import <AppKit/AppKit.h>
#include <string_view>
#include <string>

namespace desktop {
NSString *text(std::string_view value);
std::string input(NSTextField *field);
NSColor *pine();
NSColor *mint();
NSTextField *label(NSString *title, CGFloat size, NSFontWeight weight = NSFontWeightRegular);
NSTableCellView *tableCell(NSTableView *table, NSTableColumn *column, NSString *value);
NSButton *button(NSString *title, id target, SEL action);
void primary(NSButton *button);
NSStackView *stack(NSUserInterfaceLayoutOrientation orientation, CGFloat spacing);
void fillWidth(NSView *child, NSView *parent);
void pin(NSView *child, NSView *parent, CGFloat inset = 0);
NSImage *symbol(NSString *name);
NSString *postedMessage(std::size_t count);
}

// A sheet owns its controls until dismissal. Save errors are shown inline;
// validation never discards the user's input or submits a partial transaction.
@interface MNForm : NSWindowController
@property(nonatomic, readonly) NSStackView *fields;
@property(nonatomic, copy) void (^submit)(void);
@property(nonatomic, copy) void (^didSave)(void);
- (instancetype)initWithTitle:(NSString *)title save:(NSString *)action;
- (NSStackView *)addField:(NSString *)caption control:(NSView *)control;
- (NSTextField *)textField:(NSString *)caption value:(NSString *)value;
- (NSPopUpButton *)picker:(NSString *)caption titles:(NSArray<NSString *> *)titles;
- (void)presentIn:(NSWindow *)parent;
@end
