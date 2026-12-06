#import "BookWindow.h"
#include <iostream>

@interface MNApplication : NSObject <NSApplicationDelegate, NSMenuItemValidation, NSOpenSavePanelDelegate>
@property(nonatomic, strong) MNBookWindow *ledger;
@property(nonatomic, strong) NSURL *initialBook;
@end

@implementation MNApplication
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    self.ledger = [[MNBookWindow alloc] init];
    [self installMenus];
    [self.ledger showWindow:nil];
    [NSApp activateIgnoringOtherApps:YES];
    if (self.initialBook) [self useURL:self.initialBook create:NO];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender { return YES; }

- (BOOL)application:(NSApplication *)sender openFile:(NSString *)filename {
    NSURL *url = [NSURL fileURLWithPath:filename];
    if (!self.ledger) { self.initialBook = url; return YES; }
    return [self useURL:url create:NO];
}

- (BOOL)useURL:(NSURL *)url create:(BOOL)create {
    NSError *error;
    if (![self.ledger openURL:url create:create error:&error]) {
        [self.ledger.window presentError:error];
        return NO;
    }
    [NSDocumentController.sharedDocumentController noteNewRecentDocumentURL:url];
    return YES;
}

- (void)openBook:(id)sender {
    if (self.ledger.window.attachedSheet) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.title = @"Open a Moneta book";
    panel.canChooseDirectories = NO;
    panel.allowsMultipleSelection = NO;
    [panel beginSheetModalForWindow:self.ledger.window completionHandler:^(NSModalResponse response) {
        if (response == NSModalResponseOK) [self useURL:panel.URL create:NO];
    }];
}

- (void)newBook:(id)sender {
    if (self.ledger.window.attachedSheet) return;
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.title = @"Create a Moneta book";
    panel.nameFieldStringValue = @"Personal.sqlite";
    panel.prompt = @"Create";
    panel.delegate = self;
    [panel beginSheetModalForWindow:self.ledger.window completionHandler:^(NSModalResponse response) {
        if (response == NSModalResponseOK) [self useURL:panel.URL create:YES];
    }];
}

- (BOOL)panel:(id)sender validateURL:(NSURL *)url error:(NSError **)error {
    if (![NSFileManager.defaultManager fileExistsAtPath:url.path]) return YES;
    if (error) *error = [NSError errorWithDomain:@"Moneta" code:2 userInfo:@{
        NSLocalizedDescriptionKey:@"A file with that name already exists. Choose a new name or open the existing book."}];
    return NO;
}

- (void)installMenus {
    NSMenu *bar = [[NSMenu alloc] init];
    NSMenu *(^menu)(NSString *) = ^NSMenu *(NSString *title) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
        [bar addItem:item];
        item.submenu = [[NSMenu alloc] initWithTitle:title];
        return item.submenu;
    };
    NSMenu *app = menu(@"Moneta");
    [app addItemWithTitle:@"About Moneta" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"Hide Moneta" action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:@"Quit Moneta" action:@selector(terminate:) keyEquivalent:@"q"];

    NSMenu *file = menu(@"File");
    [file addItemWithTitle:@"New Book…" action:@selector(newBook:) keyEquivalent:@"n"].target = self;
    [file addItemWithTitle:@"Open Book…" action:@selector(openBook:) keyEquivalent:@"o"].target = self;
    [file addItem:NSMenuItem.separatorItem];
    [file addItemWithTitle:@"Refresh Book" action:@selector(refreshBook:) keyEquivalent:@"r"].target = self.ledger;
    [file addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];

    NSMenu *edit = menu(@"Edit");
    // Keep standard text editing shortcuts in forms, separate from durable book history.
    [edit addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    [edit addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];

    NSMenu *book = menu(@"Book");
    [book addItemWithTitle:@"New Account…" action:@selector(newAccount:) keyEquivalent:@"N"].target = self.ledger;
    [book addItemWithTitle:@"Record Transaction…" action:@selector(recordPayment:) keyEquivalent:@"t"].target = self.ledger;
    [book addItem:NSMenuItem.separatorItem];
    [book addItemWithTitle:@"Undo Book Edit" action:@selector(undoEdit:) keyEquivalent:@"["].target = self.ledger;
    [book addItemWithTitle:@"Redo Book Edit" action:@selector(redoEdit:) keyEquivalent:@"]"].target = self.ledger;
    NSMenu *window = menu(@"Window");
    [window addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [window addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
    NSApp.windowsMenu = window;
    NSApp.mainMenu = bar;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item { return !self.ledger.window.attachedSheet; }
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc > 2 || (argc == 2 && std::string_view(argv[1]) == "--help")) {
            std::cout << "Usage: Moneta [existing-book.sqlite]\n";
            return argc > 2 ? 1 : 0;
        }
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        __attribute__((objc_precise_lifetime)) MNApplication *delegate = [[MNApplication alloc] init];
        if (argc == 2 && !std::string_view(argv[1]).starts_with("-psn_")) {
            NSString *path = [NSFileManager.defaultManager stringWithFileSystemRepresentation:argv[1] length:strlen(argv[1])];
            delegate.initialBook = [NSURL fileURLWithPath:path];
        }
        NSApp.delegate = delegate;
        [NSApp run];
    }
    return 0;
}
