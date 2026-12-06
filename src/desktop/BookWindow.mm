#import "BookWindow.h"
#import "ExpenseBrowser.h"
#import "Forms.h"

#include <algorithm>

using namespace moneta;
using namespace moneta::ui;
using namespace desktop;

namespace {
enum class Page : NSInteger { overview, accounts, journal, expenses, schedules, investments, receipt };

NSArray<NSString *> *pages() {
    return @[@"Overview", @"Accounts", @"Journal", @"Expenses", @"Schedules", @"Investments", @"Receipt"];
}

const CGFloat margin = 26;

NSView *flexibleSpace() {
    NSView *space = [[NSView alloc] init];
    [space setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [space setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    return space;
}

void paint(NSView *view, NSColor *color, CGFloat radius) {
    view.wantsLayer = YES;
    view.layer.backgroundColor = color.CGColor;
    view.layer.cornerRadius = radius;
}

NSString *entryName(const Book& book, const LedgerEntry& entry) {
    if (!entry.description.empty()) return text(entry.description);
    if (entry.investment.value) return text(book.investment(entry.investment).name);
    return entryKind(entry.kind);
}

NSString *accountRoute(const Book& book, AccountId source, AccountId destination) {
    NSString *from = text(book.account(source).name);
    return destination.value ? [NSString stringWithFormat:@"%@ → %@", from, text(book.account(destination).name)] : from;
}

NSString *money(std::int64_t minor, Currency currency) {
    return text(money_text(Money{minor, currency}));
}

struct ReceiptRow { NodeId id; NSUInteger depth; };

} // namespace

@interface MNBookWindow () <NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate, NSMenuItemValidation>
@end

@implementation MNBookWindow {
    std::unique_ptr<BookDatabase> _db;
    NSURL *_url;
    Page _page;
    NSStackView *_sidebar, *_body;
    NSView *_welcome;
    NSMutableArray<NSButton *> *_nav;
    NSTextField *_bookLabel, *_status, *_empty;
    NSPopUpButton *_accountFilter, *_balanceAccount;
    NSSearchField *_search;
    NSTableView *_table;
    MNExpenseBrowser *_browser;
    NSButton *_selectionAction;
    NSString *_query;
    AccountId _filter, _balance;
    LedgerEntryId _payment;
    std::vector<LedgerEntryId> _entries;
    std::vector<ReceiptRow> _items;
}

- (instancetype)init {
    auto mask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1060, 680)
        styleMask:mask backing:NSBackingStoreBuffered defer:NO];
    if (!(self = [super initWithWindow:window])) return nil;
    window.title = @"Moneta";
    window.contentMinSize = NSMakeSize(800, 490);
    window.releasedWhenClosed = NO;
    [window center];
    [window setFrameAutosaveName:@"MonetaBookWindow"];
    _query = @"";
    NSView *root = window.contentView;
    NSVisualEffectView *rail = [[NSVisualEffectView alloc] init];
    rail.material = NSVisualEffectMaterialSidebar;
    rail.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    rail.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:rail];
    [NSLayoutConstraint activateConstraints:@[
        [rail.topAnchor constraintEqualToAnchor:root.topAnchor],
        [rail.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [rail.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
        [rail.widthAnchor constraintEqualToConstant:175]
    ]];
    _sidebar = stack(NSUserInterfaceLayoutOrientationVertical, 7);
    pin(_sidebar, rail, 14);
    [self buildSidebar];
    _body = stack(NSUserInterfaceLayoutOrientationVertical, 14);
    [root addSubview:_body];
    [NSLayoutConstraint activateConstraints:@[
        [_body.leadingAnchor constraintEqualToAnchor:rail.trailingAnchor constant:margin],
        [_body.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-margin],
        [_body.topAnchor constraintEqualToAnchor:root.topAnchor constant:margin],
        [_body.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-16]
    ]];
    [self render];
    return self;
}

- (BOOL)hasBook { return _db != nullptr; }

- (void)buildSidebar {
    NSStackView *brand = stack(NSUserInterfaceLayoutOrientationHorizontal, 5);
    NSImageView *icon = [NSImageView imageViewWithImage:NSApp.applicationIconImage];
    [icon.widthAnchor constraintEqualToConstant:32].active = YES;
    [icon.heightAnchor constraintEqualToConstant:32].active = YES;
    [brand addArrangedSubview:icon];
    [brand addArrangedSubview:label(@"Moneta", 21, NSFontWeightSemibold)];
    [_sidebar addArrangedSubview:brand];
    [_sidebar setCustomSpacing:26 afterView:brand];

    NSArray *icons = @[@"square.grid.2x2", @"wallet.pass", @"list.bullet.rectangle", @"list.bullet.indent",
        @"calendar", @"chart.line.uptrend.xyaxis"];
    _nav = [NSMutableArray array];
    for (NSInteger n = 0; n < static_cast<NSInteger>(icons.count); ++n) {
        NSString *title = pages()[n];
        NSButton *item = button(title, self, @selector(navigate:));
        item.tag = n;
        item.identifier = title;
        item.bordered = NO;
        item.alignment = NSTextAlignmentLeft;
        item.image = symbol(icons[n]);
        item.imagePosition = NSImageLeading;
        item.imageHugsTitle = YES;
        item.font = [NSFont systemFontOfSize:14 weight:NSFontWeightMedium];
        [item.heightAnchor constraintEqualToConstant:32].active = YES;
        [_nav addObject:item];
        [_sidebar addArrangedSubview:item];
        fillWidth(item, _sidebar);
    }
    [_sidebar addArrangedSubview:flexibleSpace()];
    _bookLabel = label(@"No book open", 12, NSFontWeightMedium);
    _bookLabel.textColor = NSColor.secondaryLabelColor;
    [_sidebar addArrangedSubview:_bookLabel];
    fillWidth(_bookLabel, _sidebar);
    NSButton *open = button(@"Open book…", nil, @selector(openBook:));
    open.image = symbol(@"folder");
    open.imagePosition = NSImageLeading;
    [_sidebar addArrangedSubview:open];
}

- (BOOL)openURL:(NSURL *)url create:(BOOL)create error:(NSError **)error {
    try {
        if (self.window.attachedSheet) throw std::runtime_error("Finish or cancel the current form first");
        if (!url.fileURL) throw std::invalid_argument("Select a local book file");
        const auto path = std::filesystem::path{url.fileSystemRepresentation};
        auto mode = create ? BookDatabase::OpenMode::create_new : BookDatabase::OpenMode::existing;
        auto opened = std::make_unique<BookDatabase>(mode, path);
        _db.swap(opened); // Keep the old book alive until its table delegates have been detached.
        _url = url;
        _page = Page::overview;
        _query = @"";
        _filter = {};
        _balance = {};
        self.window.representedURL = url;
        self.window.title = url.lastPathComponent;
        [self render];
        try {
            auto count = post_due(*_db, today());
            if (count) {
                [self render];
                [self setStatus:postedMessage(count)];
            }
        } catch (const std::exception& ex) {
            [self setStatus:[@"Due payments not applied: " stringByAppendingString:text(ex.what())]];
        }
        return YES;
    } catch (const std::exception& ex) {
        if (error) *error = [NSError errorWithDomain:@"Moneta" code:1
            userInfo:@{NSLocalizedDescriptionKey:text(ex.what())}];
        return NO;
    }
}

- (void)setStatus:(NSString *)message {
    _status.stringValue = message ?: @"";
    _status.toolTip = _status.stringValue;
    NSAccessibilityPostNotification(_status, NSAccessibilityValueChangedNotification);
}

- (void)navigate:(NSButton *)sender {
    if (!_db || self.window.attachedSheet) return;
    _page = static_cast<Page>(sender.tag);
    [self render];
}

- (void)render {
    // No control or table row retains a reference into a book across edits.
    _table.delegate = nil;
    _table.dataSource = nil;
    _table = nil;
    _selectionAction = nil;
    _browser = nil;
    [_welcome removeFromSuperview];
    _welcome = nil;
    _search = nil;
    _accountFilter = nil;
    _empty = nil;
    _entries.clear();
    _items.clear();
    for (NSView *view in _body.arrangedSubviews) [view removeFromSuperview];
    for (NSButton *nav in _nav) {
        nav.enabled = self.hasBook;
        Page selected = _page == Page::receipt ? Page::journal : _page;
        NSColor *tint = self.hasBook && nav.tag == static_cast<NSInteger>(selected)
            ? [NSColor colorWithSRGBRed:0.43 green:0.68 blue:0.54 alpha:0.30] : NSColor.clearColor;
        paint(nav, tint, 6);
    }
    _bookLabel.stringValue = _url.lastPathComponent ?: @"No book open";
    _bookLabel.toolTip = _url.path;
    _sidebar.superview.hidden = _body.hidden = !self.hasBook;
    if (!_db) { [self welcome]; return; }
    @autoreleasepool {
        NSStackView *header = stack(NSUserInterfaceLayoutOrientationHorizontal, 8);
        [header addArrangedSubview:label(pages()[static_cast<NSInteger>(_page)], 29, NSFontWeightSemibold)];
        [header addArrangedSubview:flexibleSpace()];
        NSString *action;
        SEL selector;
        switch (_page) {
        case Page::overview:
            action = _db->book().accounts().empty() ? @"New account…" : @"Record transaction…";
            selector = _db->book().accounts().empty() ? @selector(newAccount:) : @selector(recordPayment:);
            break;
        case Page::accounts: action = @"New account…"; selector = @selector(newAccount:); break;
        case Page::journal:
        case Page::expenses: action = @"Record transaction…"; selector = @selector(recordPayment:); break;
        case Page::schedules: action = @"New schedule…"; selector = @selector(newSchedule:); break;
        case Page::investments: action = @"New investment…"; selector = @selector(newInvestment:); break;
        case Page::receipt: action = @"Back to journal"; selector = @selector(backToJournal:); break;
        }
        if (_db->book().accounts().empty()) {
            action = @"New account…";
            selector = @selector(newAccount:);
        }
        NSButton *add = button(action, self, selector);
        primary(add);
        [header addArrangedSubview:add];
        [_body addArrangedSubview:header];
        fillWidth(header, _body);

        if (_page == Page::expenses) {
            _browser = [[MNExpenseBrowser alloc] initWithDatabase:*_db];
            [_body addArrangedSubview:_browser.view];
            fillWidth(_browser.view, _body);
            _status = label(@"", 12);
            [_body addArrangedSubview:_status];
            fillWidth(_status, _body);
            return;
        }
        if (_page == Page::overview) [self overview];
        if (_page == Page::journal) [self journalFilters];
        if (_page == Page::receipt) [self receiptRows];
        [self makeTable];
        [self reloadRows];
        [self footer];
    }
}

- (void)welcome {
    NSView *root = self.window.contentView;
    _welcome = [[NSView alloc] init];
    pin(_welcome, root);
    NSStackView *content = stack(NSUserInterfaceLayoutOrientationVertical, 13);
    content.alignment = NSLayoutAttributeCenterX;
    [_welcome addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.centerXAnchor constraintEqualToAnchor:_welcome.centerXAnchor],
        [content.centerYAnchor constraintEqualToAnchor:_welcome.centerYAnchor],
        [content.widthAnchor constraintEqualToConstant:460]
    ]];
    NSImageView *bookIcon = [NSImageView imageViewWithImage:NSApp.applicationIconImage];
    [bookIcon.widthAnchor constraintEqualToConstant:86].active = YES;
    [bookIcon.heightAnchor constraintEqualToConstant:86].active = YES;
    [content addArrangedSubview:bookIcon];
    [content addArrangedSubview:label(@"Moneta", 34, NSFontWeightSemibold)];
    NSTextField *help = [NSTextField wrappingLabelWithString:@"Open a local accounting book or create a new one."];
    help.textColor = NSColor.secondaryLabelColor;
    help.alignment = NSTextAlignmentCenter;
    help.font = [NSFont systemFontOfSize:15];
    [content addArrangedSubview:help];
    fillWidth(help, content);
    NSStackView *actions = stack(NSUserInterfaceLayoutOrientationHorizontal, 8);
    [actions addArrangedSubview:button(@"Create book…", nil, @selector(newBook:))];
    NSButton *open = button(@"Open book…", nil, @selector(openBook:));
    primary(open);
    [actions addArrangedSubview:open];
    [content addArrangedSubview:actions];
    for (NSURL *recent in [NSDocumentController sharedDocumentController].recentDocumentURLs) {
        if (![NSFileManager.defaultManager fileExistsAtPath:recent.path]) continue;
        [content setCustomSpacing:20 afterView:actions];
        [content addArrangedSubview:label(@"Last opened", 13, NSFontWeightMedium)];
        NSButton *resume = button(recent.lastPathComponent, self, @selector(openRecent:));
        resume.toolTip = recent.path;
        [content addArrangedSubview:resume];
        break;
    }
}

- (void)openRecent:(NSButton *)sender {
    NSError *error;
    if (![self openURL:[NSURL fileURLWithPath:sender.toolTip] create:NO error:&error])
        [self.window presentError:error];
}

- (void)overview {
    const Book& book = _db->book();
    NSStackView *summary = stack(NSUserInterfaceLayoutOrientationHorizontal, 12);
    summary.distribution = NSStackViewDistributionFillEqually;
    summary.alignment = NSLayoutAttributeTop;
    [_body addArrangedSubview:summary];
    fillWidth(summary, _body);
    NSStackView *balanceCard = [self cardIn:summary dark:YES heading:@"Account balance"];
    if (book.accounts().empty()) {
        [self cardValue:@"No accounts yet" in:balanceCard dark:YES];
        [self cardNote:@"Create an account to record a transaction." in:balanceCard dark:YES];
    } else {
        if (!_balance.value || _balance.value > book.accounts().size()) _balance = AccountId{1};
        [self cardValue:text(money_text(book.account(_balance).balance)) in:balanceCard dark:YES];
        _balanceAccount = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        std::size_t id = 0;
        for (const auto& account : book.accounts())
            [_balanceAccount addItemWithTitle:[NSString stringWithFormat:@"%@  (#%zu)", text(account.name), ++id]];
        [_balanceAccount selectItemAtIndex:static_cast<NSInteger>(_balance.value - 1)];
        [_balanceAccount setAccessibilityLabel:@"Balance account"];
        _balanceAccount.target = self;
        _balanceAccount.action = @selector(balanceChanged:);
        [balanceCard addArrangedSubview:_balanceAccount];
        fillWidth(_balanceAccount, balanceCard);
    }

    NSStackView *nextCard = [self cardIn:summary dark:NO heading:@"Next scheduled payment"];
    const Schedule *next = nullptr;
    for (const auto& s : book.schedules())
        if (s.next && (!next || *s.next < *next->next)) next = &s;
    if (next) {
        [self cardValue:text(money_text(next->amount)) in:nextCard dark:NO];
        [self cardNote:[NSString stringWithFormat:@"%@ · %@", text(date_text(*next->next)), text(next->description)]
            in:nextCard dark:NO];
    } else {
        [self cardValue:@"None scheduled" in:nextCard dark:NO];
        [self cardNote:@"Active schedules will appear here." in:nextCard dark:NO];
    }

    NSStackView *heading = stack(NSUserInterfaceLayoutOrientationHorizontal, 8);
    [heading addArrangedSubview:label(@"Recent postings", 17, NSFontWeightSemibold)];
    [heading addArrangedSubview:flexibleSpace()];
    [heading addArrangedSubview:button(@"View journal", self, @selector(backToJournal:))];
    [_body addArrangedSubview:heading];
    fillWidth(heading, _body);
}

- (NSStackView *)cardIn:(NSStackView *)row dark:(BOOL)dark heading:(NSString *)heading {
    NSView *panel = [[NSView alloc] init];
    paint(panel, dark ? pine() : [NSColor colorWithSRGBRed:0.87 green:0.91 blue:0.86 alpha:1], 10);
    [row addArrangedSubview:panel];
    [panel.heightAnchor constraintEqualToConstant:136].active = YES;
    NSStackView *contents = stack(NSUserInterfaceLayoutOrientationVertical, 7);
    pin(contents, panel, 16);
    NSTextField *caption = label(heading, 12, NSFontWeightSemibold);
    caption.textColor = dark ? mint() : pine();
    [contents addArrangedSubview:caption];
    return contents;
}

- (void)cardValue:(NSString *)value in:(NSStackView *)card dark:(BOOL)dark {
    NSTextField *field = label(value, 23, NSFontWeightSemibold);
    field.textColor = dark ? NSColor.whiteColor : pine();
    field.toolTip = value;
    [card addArrangedSubview:field];
    fillWidth(field, card);
    [card addArrangedSubview:flexibleSpace()];
}

- (void)cardNote:(NSString *)value in:(NSStackView *)card dark:(BOOL)dark {
    NSTextField *field = label(value, 12);
    field.textColor = dark ? mint() : pine();
    field.toolTip = value;
    [card addArrangedSubview:field];
    fillWidth(field, card);
}

- (void)balanceChanged:(NSPopUpButton *)sender {
    _balance = AccountId{static_cast<std::uint64_t>(sender.indexOfSelectedItem + 1)};
    [self render];
}

- (void)journalFilters {
    NSStackView *bar = stack(NSUserInterfaceLayoutOrientationHorizontal, 8);
    _search = [[NSSearchField alloc] init];
    _search.placeholderString = @"Search description, account, type or date";
    [_search setAccessibilityLabel:@"Search journal"];
    _search.stringValue = _query;
    _search.delegate = self;
    [bar addArrangedSubview:_search];
    _accountFilter = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [_accountFilter setAccessibilityLabel:@"Filter by account"];
    [_accountFilter addItemWithTitle:@"All accounts"];
    std::size_t id = 0;
    for (const auto& a : _db->book().accounts())
        [_accountFilter addItemWithTitle:[NSString stringWithFormat:@"%@  (#%zu)", text(a.name), ++id]];
    if (_filter.value > id) _filter = {};
    [_accountFilter selectItemAtIndex:static_cast<NSInteger>(_filter.value)];
    _accountFilter.target = self;
    _accountFilter.action = @selector(filterChanged:);
    [bar addArrangedSubview:_accountFilter];
    [_accountFilter.widthAnchor constraintLessThanOrEqualToConstant:210].active = YES;
    [_body addArrangedSubview:bar];
    fillWidth(bar, _body);
}

- (void)controlTextDidChange:(NSNotification *)notification {
    if (notification.object == _search) {
        _query = _search.stringValue;
        [self reloadRows];
    }
}

- (void)filterChanged:(NSPopUpButton *)sender {
    _filter = AccountId{static_cast<std::uint64_t>(sender.indexOfSelectedItem)};
    [self reloadRows];
}

- (void)receiptRows {
    const Book& book = _db->book();
    const auto& entry = book.entry(_payment);
    const auto currency = book.account(entry.account).balance.currency();
    const auto& tree = book.expenses(currency);
    NSString *detail = [NSString stringWithFormat:@"%@  ·  %@  ·  %@  ·  %@",
        entryName(book, entry), text(book.account(entry.account).name), text(date_text(entry.date)), money(-entry.change, currency)];
    NSTextField *caption = label(detail, 14);
    caption.toolTip = detail;
    [_body addArrangedSubview:caption];
    fillWidth(caption, _body);
    std::vector<ReceiptRow> pending{{entry.purchase, 0}};
    while (!pending.empty()) {
        auto row = pending.back();
        pending.pop_back();
        _items.push_back(row);
        const auto& children = tree.node(row.id).children;
        for (auto it = children.rbegin(); it != children.rend(); ++it) pending.push_back({*it, row.depth + 1});
    }
}

- (void)makeTable {
    NSArray<NSString *> *columns;
    NSArray<NSNumber *> *widths;
    switch (_page) {
    case Page::expenses: return; // Has a native outline, not a flat table.
    case Page::overview:
    case Page::journal:
        columns = @[@"Date", @"Description", @"Type", @"Account(s)", @"Amount"]; widths = @[@95,@175,@95,@130,@140]; break;
    case Page::accounts:
        columns = @[@"Account", @"Type", @"Currency", @"Balance"]; widths = @[@230,@110,@85,@160]; break;
    case Page::schedules:
        columns = @[@"Schedule", @"Account(s)", @"Amount", @"Repeat", @"Next due"]; widths = @[@185,@140,@135,@80,@100]; break;
    case Page::investments:
        columns = @[@"Investment", @"Account", @"Principal", @"Annual rate", @"Funded", @"Redeemed"];
        widths = @[@140,@100,@110,@80,@90,@90]; break;
    case Page::receipt:
        columns = @[@"Item", @"Amount"]; widths = @[@320,@160]; break;
    }
    NSScrollView *scroll = [[NSScrollView alloc] init];
    scroll.hasVerticalScroller = YES;
    scroll.hasHorizontalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.borderType = NSBezelBorder;
    _table = [[NSTableView alloc] init];
    _table.identifier = @"records";
    [_table setAccessibilityLabel:pages()[static_cast<NSInteger>(_page)]];
    _table.rowHeight = 32;
    _table.usesAlternatingRowBackgroundColors = YES;
    _table.allowsColumnReordering = NO;
    _table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    for (NSUInteger i = 0; i < columns.count; ++i) {
        NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:columns[i]];
        col.title = columns[i];
        col.minWidth = MIN(widths[i].doubleValue, 76);
        col.width = widths[i].doubleValue;
        [_table addTableColumn:col];
    }
    _table.dataSource = self;
    _table.delegate = self;
    _table.target = self;
    _table.doubleAction = @selector(activateSelection:);
    scroll.documentView = _table;
    // The empty state uses the same container as the table so that the header
    // stays in place when a search returns zero rows.
    NSView *area = [[NSView alloc] init];
    pin(scroll, area);
    _empty = label(@"", 14);
    _empty.textColor = NSColor.secondaryLabelColor;
    _empty.translatesAutoresizingMaskIntoConstraints = NO;
    [area addSubview:_empty];
    [NSLayoutConstraint activateConstraints:@[
        [_empty.centerXAnchor constraintEqualToAnchor:area.centerXAnchor],
        [_empty.centerYAnchor constraintEqualToAnchor:area.centerYAnchor constant:9],
        [_empty.widthAnchor constraintLessThanOrEqualToAnchor:area.widthAnchor constant:-16]
    ]];
    [_body addArrangedSubview:area];
    fillWidth(area, _body);
    [area.heightAnchor constraintGreaterThanOrEqualToConstant:85].active = YES;
}

- (void)reloadRows {
    const auto& book = _db->book();
    if (_page == Page::overview || _page == Page::journal) {
        _entries.clear();
        for (auto i = book.journal().size(); i > 0; --i) {
            @autoreleasepool {
                const auto& e = book.journal()[i - 1];
                if (_page == Page::journal) {
                    if (_filter.value && e.account != _filter && e.other != _filter) continue;
                    if (_query.length) {
                        NSString *searchable = [NSString stringWithFormat:@"%@ %@ %@ %@", entryName(book, e),
                            accountRoute(book, e.account, e.other), entryKind(e.kind), text(date_text(e.date))];
                        if (![searchable localizedCaseInsensitiveContainsString:_query]) continue;
                    }
                }
                _entries.push_back(LedgerEntryId{i});
                if (_page == Page::overview && _entries.size() == 8) break;
            }
        }
    }
    [_table deselectAll:nil];
    [_table reloadData];
    _empty.hidden = _table.numberOfRows != 0;
    switch (_page) {
    case Page::expenses: break;
    case Page::journal:
    case Page::overview:
        _empty.stringValue = book.journal().empty() ? @"No postings yet." : @"No matching postings."; break;
    case Page::accounts: _empty.stringValue = @"Create an account to start tracking its balance."; break;
    case Page::schedules: _empty.stringValue = @"No recurring payments scheduled."; break;
    case Page::investments: _empty.stringValue = @"No investment lots yet."; break;
    case Page::receipt: break;
    }
    [self updateSelection];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    if (!_db) return 0;
    const auto& book = _db->book();
    switch (_page) {
    case Page::expenses: return 0;
    case Page::overview:
    case Page::journal: return _entries.size();
    case Page::accounts: return book.accounts().size();
    case Page::schedules: return book.schedules().size();
    case Page::investments: return book.investments().size();
    case Page::receipt: return _items.size();
    }
}

- (NSString *)valueForRow:(std::size_t)row column:(NSInteger)column {
    const Book& book = _db->book();
    switch (_page) {
    case Page::expenses: return @"";
    case Page::accounts: {
        const auto& a = book.accounts()[row];
        switch (column) {
        case 0: return text(a.name);
        case 1: return accountKind(a.kind);
        case 2: return text(a.balance.currency().code());
        default: return text(money_text(a.balance));
        }
    }
    case Page::overview:
    case Page::journal: {
        const auto& e = book.entry(_entries[row]);
        switch (column) {
        case 0: return text(date_text(e.date));
        case 1: return entryName(book, e);
        case 2: return entryKind(e.kind);
        case 3: return accountRoute(book, e.account, e.other);
        default: {
            NSString *from = money(e.change, book.account(e.account).balance.currency());
            return e.other.value ? [NSString stringWithFormat:@"%@ → +%@", from,
                money(e.other_change, book.account(e.other).balance.currency())] : from;
        }
        }
    }
    case Page::schedules: {
        const auto& s = book.schedules()[row];
        switch (column) {
        case 0: return text(s.description);
        case 1: return accountRoute(book, s.account, s.terms.destination);
        case 2: {
            NSString *paid = text(money_text(s.amount));
            if (s.terms.received && s.amount.currency() != s.terms.received->currency())
                return [NSString stringWithFormat:@"%@ → %@", paid, text(money_text(*s.terms.received))];
            return paid;
        }
        case 3: return frequencyName(s.frequency);
        default: return s.next ? text(date_text(*s.next)) : @"Stopped";
        }
    }
    case Page::investments: {
        const auto& lot = book.investments()[row];
        switch (column) {
        case 0: return text(lot.name);
        case 1: return text(book.account(lot.settlement).name);
        case 2: return text(money_text(lot.principal));
        case 3: return [NSString stringWithFormat:@"%u.%02u%%", lot.annual_basis_points / 100, lot.annual_basis_points % 100];
        case 4: return text(date_text(lot.start));
        default: return lot.redeemed ? text(date_text(*lot.redeemed)) : @"Open";
        }
    }
    case Page::receipt: {
        const auto currency = book.account(book.entry(_payment).account).balance.currency();
        const auto& node = book.expenses(currency).node(_items[row].id);
        if (column) return money(node.amount_minor_units, currency);
        const auto depth = std::min<NSUInteger>(_items[row].depth, 12);
        NSString *indent = [@"" stringByPaddingToLength:depth * 2 withString:@"　" startingAtIndex:0];
        return [indent stringByAppendingString:text(node.name)];
    }
    }
}

- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    return tableCell(table, column, [self valueForRow:row column:[table.tableColumns indexOfObjectIdenticalTo:column]]);
}

- (void)footer {
    NSStackView *row = stack(NSUserInterfaceLayoutOrientationHorizontal, 6);
    _status = label(@"", 12);
    _status.identifier = @"status";
    _status.textColor = NSColor.secondaryLabelColor;
    [_status setContentCompressionResistancePriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [row addArrangedSubview:_status];
    [row addArrangedSubview:flexibleSpace()];
    NSString *action;
    switch (_page) {
    case Page::expenses: return;
    case Page::accounts: action = @"View account journal"; break;
    case Page::overview:
    case Page::journal: action = @"View receipt"; break;
    case Page::receipt: action = @"Split item…"; break;
    case Page::schedules:
        [row addArrangedSubview:button(@"Post due…", self, @selector(postDue:))];
        action = @"Stop schedule…"; break;
    case Page::investments: action = @"Redeem…"; break;
    }
    _selectionAction = button(action, self, @selector(activateSelection:));
    [row addArrangedSubview:_selectionAction];
    [_body addArrangedSubview:row];
    fillWidth(row, _body);
    [self updateSelection];
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification { [self updateSelection]; }

- (void)updateSelection {
    NSInteger selected = _table.selectedRow;
    BOOL active = selected >= 0 && selected < _table.numberOfRows;
    if (active) {
        const Book& book = _db->book();
        switch (_page) {
        case Page::expenses: break;
        case Page::overview:
        case Page::journal: active = creates_receipt(book.entry(_entries[selected]).kind); break;
        case Page::schedules: active = book.schedules()[selected].next.has_value(); break;
        case Page::investments: active = !book.investments()[selected].redeemed; break;
        case Page::receipt: {
            const auto currency = book.account(book.entry(_payment).account).balance.currency();
            active = book.expenses(currency).node(_items[selected].id).children.empty();
            break;
        }
        case Page::accounts: break;
        }
    }
    _selectionAction.enabled = active;
}

- (void)activateSelection:(id)sender {
    if (!_selectionAction.enabled || self.window.attachedSheet) return;
    const auto selected = static_cast<std::size_t>(_table.selectedRow);
    switch (_page) {
    case Page::expenses: break;
    case Page::overview:
    case Page::journal:
        _payment = _entries[selected];
        _page = Page::receipt;
        [self render];
        break;
    case Page::accounts:
        _query = @"";
        _filter = AccountId{selected + 1};
        [self backToJournal:nil];
        break;
    case Page::schedules:
        [self showForm:stopForm(*_db, ScheduleId{selected + 1}) message:@"Schedule stopped."];
        break;
    case Page::investments:
        [self showForm:redeemForm(*_db, InvestmentId{selected + 1}) message:@"Investment redeemed."];
        break;
    case Page::receipt:
        [self showForm:splitForm(*_db, _payment, _items[selected].id) message:@"Receipt split. Balance unchanged."];
        break;
    }
}

- (void)backToJournal:(id)sender {
    _page = Page::journal;
    [self render];
}

- (void)showForm:(MNForm *)form message:(NSString *)message {
    form.didSave = ^{
        [self render];
        [self setStatus:message];
    };
    [form presentIn:self.window];
}

- (void)newAccount:(id)sender {
    if (_db && !self.window.attachedSheet)
        [self showForm:accountForm(*_db) message:@"Account created."];
}

- (void)startPayment:(EntryKind)kind recurring:(BOOL)recurring {
    if (!_db || self.window.attachedSheet) return;
    if (_db->book().accounts().empty()) {
        [self newAccount:nil];
        return;
    }
    __block NSString *message = @"Transaction recorded.";
    MNForm *form = paymentForm(*_db, recurring, kind, ^(std::size_t count) {
        message = [@"Schedule created. " stringByAppendingString:postedMessage(count)];
    });
    form.didSave = ^{ [self render]; [self setStatus:message]; };
    [form presentIn:self.window];
}

- (void)recordPayment:(id)sender { [self startPayment:EntryKind::expense recurring:NO]; }
- (void)newSchedule:(id)sender { [self startPayment:EntryKind::expense recurring:YES]; }
- (void)newInvestment:(id)sender { [self startPayment:EntryKind::invest recurring:NO]; }

- (void)postDue:(id)sender {
    if (self.window.attachedSheet) return;
    ScheduleId id;
    const NSInteger row = _table.selectedRow;
    if (row >= 0 && _db->book().schedules()[row].next) id = ScheduleId{static_cast<std::uint64_t>(row + 1)};
    __block NSString *message;
    MNForm *form = dueForm(*_db, id, ^(std::size_t count) { message = postedMessage(count); });
    form.didSave = ^{ [self render]; [self setStatus:message]; };
    [form presentIn:self.window];
}

- (void)changeRevision:(SEL)operation {
    if (!_db || self.window.attachedSheet) return;
    try {
        NSString *message;
        if (operation == @selector(undoEdit:)) message = _db->undo() ? @"Edit undone." : @"Nothing to undo.";
        else if (operation == @selector(redoEdit:)) message = _db->redo() ? @"Edit redone." : @"Nothing to redo.";
        else { _db->refresh(); message = @"Book refreshed."; }
        // IDs may have disappeared or been reused on a different branch.
        if (_page == Page::receipt) _page = Page::journal;
        _filter = {};
        _balance = {};
        [self render];
        [self setStatus:message];
    } catch (const std::exception& ex) {
        [self setStatus:text(ex.what())];
    }
}
- (void)undoEdit:(id)sender { [self changeRevision:_cmd]; }
- (void)redoEdit:(id)sender { [self changeRevision:_cmd]; }
- (void)refreshBook:(id)sender { [self changeRevision:_cmd]; }
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    return self.hasBook && !self.window.attachedSheet;
}

@end
