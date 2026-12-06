// Drive AppKit controls in-process; no Accessibility permission or personal book is needed.
#import "BookWindow.h"
#include "book_actions.hpp"
#include <iostream>

using namespace moneta;
using namespace moneta::ui;
using namespace desktop;

namespace {
void check(bool ok, const char *message) {
    if (!ok) throw std::runtime_error(message);
}

void settle() {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.04]];
}

NSView *find(NSView *view, BOOL (^matches)(NSView *)) {
    if (matches(view)) return view;
    for (NSView *child in view.subviews) {
        if (auto result = find(child, matches)) return result;
    }
    return nil;
}

NSView *control(NSWindow *w, NSString *identifier) {
    auto found = find(w.contentView, ^BOOL(NSView *v) { return [v.identifier isEqualToString:identifier]; });
    if (!found) throw std::runtime_error("Missing control: " + std::string(identifier.UTF8String));
    return found;
}

void click(NSWindow *w, NSString *title) {
    NSButton *b = (NSButton *)find(w.contentView, ^BOOL(NSView *v) {
        return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:title];
    });
    if (!b || !b.enabled) throw std::runtime_error("Unavailable button: " + std::string(title.UTF8String));
    [b performClick:nil];
    settle();
}

void set(NSWindow *w, NSString *id, NSString *value) {
    ((NSTextField *)control(w, id)).stringValue = value;
}

NSView *field(NSWindow *w, NSString *caption) {
    auto result = find(w.contentView, ^BOOL(NSView *v) {
        return [v isKindOfClass:NSControl.class] && [v.accessibilityLabel isEqualToString:caption];
    });
    if (!result) throw std::runtime_error("Missing field: " + std::string(caption.UTF8String));
    return result;
}

void choose(NSWindow *w, NSString *id, NSInteger tag) {
    NSPopUpButton *p = (NSPopUpButton *)control(w, id);
    check([p selectItemWithTag:tag], "Missing popup choice");
    [p sendAction:p.action to:p.target];
}

void save(NSWindow *owner) {
    check(owner.attachedSheet != nil, "Expected an edit sheet");
    [(NSButton *)control(owner.attachedSheet, @"save") performClick:nil];
    for (int n = 0; owner.attachedSheet && n < 20; ++n) settle();
    check(!owner.attachedSheet, "Valid form did not save");
    settle();
}

void selectRow(NSWindow *w, NSInteger row) {
    NSTableView *t = (NSTableView *)control(w, @"records");
    check(t.numberOfRows > row, "Missing table row");
    [t selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
}

void setComponents(NSView *v, unsigned& index) {
    if ([v isKindOfClass:NSTextField.class] && [((NSTextField *)v).placeholderString isEqualToString:@"Component"]) {
        auto row = (NSStackView *)v.superview;
        if (index++ == 0) {
            ((NSTextField *)row.arrangedSubviews[0]).stringValue = @"Coffee";
            ((NSTextField *)row.arrangedSubviews[1]).stringValue = @"2.00";
        } else {
            ((NSTextField *)row.arrangedSubviews[0]).stringValue = @"Tea";
            ((NSTextField *)row.arrangedSubviews[1]).stringValue = @"2.25";
        }
    }
    for (NSView *child in v.subviews) setComponents(child, index);
}

void organizeExpense(NSWindow *w, NSURL *url) {
    click(w, @"Expenses");
    click(w, @"New category…");
    ((NSTextField *)field(w.attachedSheet, @"Category name")).stringValue = @"Food";
    save(w);
    NSOutlineView *outline = (NSOutlineView *)control(w, @"expenseTree");
    check(outline.numberOfRows == 2, "Purchase and new category should both be visible");
    [outline selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    click(w, @"Organize selection…");
    [(NSPopUpButton *)field(w.attachedSheet, @"Parent category") selectItemWithTitle:@"Food"];
    ((NSTextField *)field(w.attachedSheet, @"Add tag (existing or new)")).stringValue = @"Pantry";
    save(w);
    click(w, @"Filters…");
    [(NSPopUpButton *)field(w.attachedSheet, @"Tag") selectItemWithTitle:@"Pantry"];
    save(w);
    check(outline.numberOfRows == 1, "Filter should show one matching category");
    [outline expandItem:[outline itemAtRow:0]];
    check(outline.numberOfRows == 2, "Filtered category lost its matching purchase");
    const auto book = Book::load(url.fileSystemRepresentation);
    const auto& tree = book.expenses(Currency{"INR", 2});
    check(tree.total_by_tag(tree.root_id(), "Pantry").minor_units() == 425,
        "Classification did not persist or double-counted a split");
}

void checkCLI(NSString *cli, NSURL *url) {
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:cli];
    task.arguments = @[url.path];
    NSPipe *input = [NSPipe pipe], *output = [NSPipe pipe];
    task.standardInput = input;
    task.standardOutput = output;
    NSError *error;
    if (![task launchAndReturnError:&error]) throw std::runtime_error(error.localizedDescription.UTF8String);
    [input.fileHandleForWriting writeData:[@"accounts\njournal\nquit\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [input.fileHandleForWriting closeFile];
    NSString *log = [[NSString alloc] initWithData:output.fileHandleForReading.readDataToEndOfFile
        encoding:NSUTF8StringEncoding];
    [task waitUntilExit];
    check(task.terminationStatus == 0 && [log containsString:@"Wallet (cash): 90.75 INR"] &&
        [log containsString:@"Groceries"], "The CLI could not read the desktop postings");
}

void workflow(NSURL *url, NSString *cli) {
    NSError *error;
    MNBookWindow *controller = [[MNBookWindow alloc] init];
    NSWindow *w = controller.window;
    w.animationBehavior = NSWindowAnimationBehaviorNone;
    [w orderBack:nil];
    check(![controller openURL:url create:NO error:&error] && ![NSFileManager.defaultManager fileExistsAtPath:url.path],
        "Open Book created a missing file");
    check([controller openURL:url create:YES error:&error], "Cannot create book");
    check(![controller openURL:url create:YES error:&error], "New Book accepted an existing path");

    click(w, @"New account…");
    set(w.attachedSheet, @"name", @"Wallet");
    set(w.attachedSheet, @"opening", @"100");
    save(w);

    click(w, @"Record transaction…");
    set(w.attachedSheet, @"description", @"Groceries");
    set(w.attachedSheet, @"amount", @"4.005");
    [(NSButton *)control(w.attachedSheet, @"save") performClick:nil];
    check(w.attachedSheet && BookDatabase(url.fileSystemRepresentation).book().journal().size() == 1,
        "Invalid precision persisted a posting");
    set(w.attachedSheet, @"amount", @"4.25");
    save(w);

    click(w, @"Journal");
    selectRow(w, 0);
    click(w, @"View receipt");
    selectRow(w, 0);
    click(w, @"Split item…");
    unsigned components = 0;
    setComponents(w.attachedSheet.contentView, components);
    check(components == 2, "Expected two receipt component fields");
    save(w);
    check(((NSTableView *)control(w, @"records")).numberOfRows == 3, "Receipt split not displayed");
    organizeExpense(w, url);

    click(w, @"Schedules");
    click(w, @"New schedule…");
    choose(w.attachedSheet, @"kind", static_cast<NSInteger>(EntryKind::subscription));
    set(w.attachedSheet, @"description", @"Music");
    set(w.attachedSheet, @"amount", @"5.00");
    set(w.attachedSheet, @"date", @"2200-01-01");
    save(w);
    click(w, @"Post due…");
    set(w.attachedSheet, @"date", @"2200-01-01");
    save(w);
    selectRow(w, 0);
    click(w, @"Stop schedule…");
    save(w);

    click(w, @"Investments");
    click(w, @"New investment…");
    set(w.attachedSheet, @"description", @"Bond");
    set(w.attachedSheet, @"amount", @"10");
    save(w);
    selectRow(w, 0);
    click(w, @"Redeem…");
    save(w);

    [controller undoEdit:nil];
    check(!BookDatabase(url.fileSystemRepresentation).book().investments().front().redeemed, "Undo failed");
    [controller redoEdit:nil];
    check(BookDatabase(url.fileSystemRepresentation).book().investments().front().redeemed.has_value(), "Redo failed");
    check([controller openURL:url create:NO error:&error], "Could not reopen book");
    checkCLI(cli, url);

    // A CLI edit while a form is open must not be overwritten by that form.
    click(w, @"Record transaction…");
    set(w.attachedSheet, @"description", @"Stale edit");
    set(w.attachedSheet, @"amount", @"1");
    {
        BookDatabase other{url.fileSystemRepresentation};
        other.edit("External account", [](Book& b) { b.open_account("Other", Currency{"JPY", 0}); });
    }
    [(NSButton *)control(w.attachedSheet, @"save") performClick:nil];
    check(w.attachedSheet && BookDatabase(url.fileSystemRepresentation).book().journal().size() == 5,
        "Stale edit was not rejected");
    click(w.attachedSheet, @"Cancel");
    [controller refreshBook:nil];
    click(w, @"Accounts");
    check(((NSTableView *)control(w, @"records")).numberOfRows == 2, "Refresh missed the other writer");
    [w orderOut:nil];
}
} // namespace

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2) return 2;
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        NSURL *dir = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
            URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        NSError *error;
        if (![NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:NO attributes:nil error:&error])
            return 1;
        int result = 0;
        try {
            workflow([dir URLByAppendingPathComponent:@"Desktop.sqlite"], [NSString stringWithUTF8String:argv[1]]);
        } catch (const std::exception& ex) {
            std::cerr << ex.what() << '\n';
            result = 1;
        }
        [NSFileManager.defaultManager removeItemAtURL:dir error:nil];
        return result;
    }
}
