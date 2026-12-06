#import "Controls.h"
#include "book_actions.hpp"

namespace desktop {
NSString *text(std::string_view value) {
    if (value.empty()) return @"";
    return [[NSString alloc] initWithBytes:value.data() length:value.size() encoding:NSUTF8StringEncoding]
        ?: [[NSString alloc] initWithBytes:value.data() length:value.size() encoding:NSISOLatin1StringEncoding];
}

std::string input(NSTextField *field) {
    NSString *trimmed = [field.stringValue stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSData *data = [trimmed dataUsingEncoding:NSUTF8StringEncoding];
    return data.length ? std::string{static_cast<const char *>(data.bytes), data.length} : std::string{};
}

NSColor *pine() { return [NSColor colorWithSRGBRed:0.075 green:0.25 blue:0.21 alpha:1]; }
NSColor *mint() { return [NSColor colorWithSRGBRed:0.74 green:0.92 blue:0.78 alpha:1]; }

NSTextField *label(NSString *title, CGFloat size, NSFontWeight weight) {
    NSTextField *field = [NSTextField labelWithString:title];
    field.font = [NSFont systemFontOfSize:size weight:weight];
    field.lineBreakMode = NSLineBreakByTruncatingTail;
    return field;
}

NSTableCellView *tableCell(NSTableView *table, NSTableColumn *column, NSString *value) {
    NSTableCellView *cell = [table makeViewWithIdentifier:column.identifier owner:nil];
    if (!cell) {
        cell = [[NSTableCellView alloc] init];
        cell.identifier = column.identifier;
        NSTextField *field = label(@"", 13);
        if ([@[@"Amount", @"Balance", @"Principal"] containsObject:column.identifier]) {
            field.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightMedium];
            field.alignment = NSTextAlignmentRight;
        }
        field.translatesAutoresizingMaskIntoConstraints = NO;
        [cell addSubview:field];
        cell.textField = field;
        [NSLayoutConstraint activateConstraints:@[
            [field.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:3],
            [field.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-3],
            [field.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]
        ]];
    }
    cell.textField.stringValue = value;
    cell.toolTip = value;
    return cell;
}

NSButton *button(NSString *title, id target, SEL action) {
    NSButton *result = [NSButton buttonWithTitle:title target:target action:action];
    result.bezelStyle = NSBezelStyleRounded;
    return result;
}

void primary(NSButton *control) {
    control.bezelColor = pine();
}

NSStackView *stack(NSUserInterfaceLayoutOrientation orientation, CGFloat spacing) {
    NSStackView *result = [[NSStackView alloc] init];
    result.orientation = orientation;
    result.alignment = orientation == NSUserInterfaceLayoutOrientationVertical
        ? NSLayoutAttributeLeading : NSLayoutAttributeCenterY;
    result.spacing = spacing;
    result.translatesAutoresizingMaskIntoConstraints = NO;
    return result;
}

void fillWidth(NSView *child, NSView *parent) {
    [child.widthAnchor constraintEqualToAnchor:parent.widthAnchor].active = YES;
}

void pin(NSView *child, NSView *parent, CGFloat inset) {
    child.translatesAutoresizingMaskIntoConstraints = NO;
    [parent addSubview:child];
    [NSLayoutConstraint activateConstraints:@[
        [child.leadingAnchor constraintEqualToAnchor:parent.leadingAnchor constant:inset],
        [child.trailingAnchor constraintEqualToAnchor:parent.trailingAnchor constant:-inset],
        [child.topAnchor constraintEqualToAnchor:parent.topAnchor constant:inset],
        [child.bottomAnchor constraintEqualToAnchor:parent.bottomAnchor constant:-inset]
    ]];
}

NSImage *symbol(NSString *name) {
    if (@available(macOS 11.0, *)) return [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
    return nil;
}

NSString *postedMessage(std::size_t count) {
    NSString *summary = [NSString stringWithFormat:@"%zu scheduled payment%@ posted.", count, count == 1 ? @"" : @"s"];
    return count == moneta::ui::batch_limit
        ? [summary stringByAppendingString:@" Run due payments again to check for more."] : summary;
}
} // namespace desktop

using namespace desktop;

@implementation MNForm {
    NSStackView *_fields;
    NSTextField *_error;
    NSButton *_save;
}

- (instancetype)initWithTitle:(NSString *)title save:(NSString *)action {
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 470, 420)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    if (!(self = [super initWithWindow:panel])) return nil;
    panel.title = title;
    panel.releasedWhenClosed = NO;

    NSStackView *body = stack(NSUserInterfaceLayoutOrientationVertical, 14);
    pin(body, panel.contentView, 20);
    [body addArrangedSubview:label(title, 21, NSFontWeightSemibold)];

    NSScrollView *scroll = [[NSScrollView alloc] init];
    scroll.drawsBackground = NO;
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    [body addArrangedSubview:scroll];
    fillWidth(scroll, body);

    NSView *document = [[NSView alloc] init];
    document.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.documentView = document;
    [document.widthAnchor constraintEqualToAnchor:scroll.contentView.widthAnchor].active = YES;
    _fields = stack(NSUserInterfaceLayoutOrientationVertical, 10);
    pin(_fields, document, 5);

    _error = [NSTextField wrappingLabelWithString:@""];
    _error.textColor = NSColor.systemRedColor;
    _error.hidden = YES;
    [_error setAccessibilityRole:NSAccessibilityStaticTextRole];
    [body addArrangedSubview:_error];
    fillWidth(_error, body);

    NSStackView *buttons = stack(NSUserInterfaceLayoutOrientationHorizontal, 8);
    NSButton *cancel = button(@"Cancel", self, @selector(cancel:));
    cancel.keyEquivalent = @"\033";
    _save = button(action, self, @selector(save:));
    _save.identifier = @"save";
    primary(_save);
    _save.keyEquivalent = @"\r";
    [buttons addArrangedSubview:cancel];
    [buttons addArrangedSubview:_save];
    [body addArrangedSubview:buttons];
    [buttons.trailingAnchor constraintEqualToAnchor:body.trailingAnchor].active = YES;
    // The vertical stack aligns rows to the leading edge by default. Let this row
    // fill the width and put the native action buttons at the trailing edge.
    NSView *space = [[NSView alloc] init];
    [buttons insertArrangedSubview:space atIndex:0];
    [space setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    return self;
}

- (NSStackView *)addField:(NSString *)caption control:(NSView *)control {
    NSStackView *row = stack(NSUserInterfaceLayoutOrientationVertical, 3);
    NSTextField *captionLabel = label(caption, 12, NSFontWeightMedium);
    [row addArrangedSubview:captionLabel];
    [row addArrangedSubview:control];
    [control setAccessibilityLabel:caption];
    fillWidth(control, row);
    [_fields addArrangedSubview:row];
    fillWidth(row, _fields);
    return row;
}

- (NSTextField *)textField:(NSString *)caption value:(NSString *)value {
    NSTextField *field = [NSTextField textFieldWithString:value];
    field.usesSingleLineMode = YES;
    [self addField:caption control:field];
    return field;
}

- (NSPopUpButton *)picker:(NSString *)caption titles:(NSArray<NSString *> *)titles {
    NSPopUpButton *popup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [popup addItemsWithTitles:titles];
    [self addField:caption control:popup];
    return popup;
}

- (void)presentIn:(NSWindow *)parent {
    // Fit short forms while allowing long payment and receipt forms to scroll.
    CGFloat available = (parent.screen ?: NSScreen.mainScreen).visibleFrame.size.height - 110;
    CGFloat height = MIN(MAX(230, _fields.fittingSize.height + 155), MIN(700, available));
    [self.window setContentSize:NSMakeSize(470, height)];
    [parent beginSheet:self.window completionHandler:^(NSModalResponse response) {
        if (response == NSModalResponseOK && self.didSave) self.didSave();
        self.submit = nil;
        self.didSave = nil;
    }];
    [[_fields enclosingScrollView].documentView scrollPoint:NSMakePoint(0, _fields.bounds.size.height)];
}

- (void)cancel:(id)sender {
    [self.window.sheetParent endSheet:self.window returnCode:NSModalResponseCancel];
}

- (void)save:(id)sender {
    try {
        self.submit();
    } catch (const std::exception& error) {
        _error.stringValue = text(error.what());
        _error.hidden = NO;
        NSAccessibilityPostNotification(_error, NSAccessibilityValueChangedNotification);
        return;
    }
    [self.window.sheetParent endSheet:self.window returnCode:NSModalResponseOK];
}
@end
