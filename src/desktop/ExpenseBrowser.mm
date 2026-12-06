#import "ExpenseBrowser.h"
#include "book_actions.hpp"

#include <algorithm>
#include <set>

using namespace moneta;
using namespace moneta::ui;
using namespace desktop;

namespace {
NSNumber *itemKey(NodeId id) { return @(id.value); }
NodeId itemID(NSNumber *item) { return NodeId{item.unsignedLongLongValue}; }

void addChoice(NSPopUpButton *picker, NSString *title, std::uint64_t id) {
    // Names are not unique in a book. Keep the displayed label separate from the stable ID.
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
    item.representedObject = @(id);
    [picker.menu addItem:item];
}

NSPopUpButton *categories(MNForm *form, const ExpenseTree& tree, NodeId initial, NodeId exclude = {}) {
    NSPopUpButton *picker = [form picker:@"Parent category" titles:@[]];
    std::vector<std::pair<NodeId, int>> pending{{tree.root_id(), 0}};
    while (!pending.empty()) {
        auto [id, depth] = pending.back();
        pending.pop_back();
        if (id == exclude) continue;
        const auto& node = tree.node(id);
        addChoice(picker, text(node.name), id.value);
        picker.lastItem.indentationLevel = std::min(depth, 15);
        if (id == initial) [picker selectItem:picker.lastItem];
        for (auto it = node.children.rbegin(); it != node.children.rend(); ++it)
            if (tree.node(*it).kind == NodeKind::group) pending.emplace_back(*it, depth + 1);
    }
    return picker;
}
} // namespace

@interface MNExpenseBrowser () <NSOutlineViewDataSource, NSOutlineViewDelegate>
@end

@implementation MNExpenseBrowser {
    BookDatabase *_db;
    std::optional<Currency> _currency;
    NSOutlineView *_outline;
    NSButton *_organize, *_clear;
    NSTextField *_summary, *_filterSummary;
    QueryFilter _filter;
    std::string _from, _through;
    // Only a filtered view needs a temporary child index. Without filters AppKit
    // queries the tree directly, so opening this pane doesn't copy all its nodes.
    std::unordered_map<std::uint64_t, std::vector<NodeId>> _children;
    std::unordered_map<std::uint64_t, std::int64_t> _amounts;
    NSMutableDictionary<NSNumber *, NSNumber *> *_keys;
}

- (instancetype)initWithDatabase:(BookDatabase&)db {
    if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
    _db = &db;
    _keys = [NSMutableDictionary dictionary];
    return self;
}

- (void)loadView {
    NSStackView *body = stack(NSUserInterfaceLayoutOrientationVertical, 10);
    self.view = body;
    const auto& accounts = _db->book().accounts();
    if (accounts.empty()) {
        [body addArrangedSubview:label(@"Create an account to start an expense tree.", 14)];
        [body addArrangedSubview:[[NSView alloc] init]];
        return;
    }
    _currency = accounts.front().balance.currency();
    NSStackView *bar = stack(NSUserInterfaceLayoutOrientationHorizontal, 8);
    NSPopUpButton *currencies = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [currencies setAccessibilityLabel:@"Expense currency"];
    std::set<std::string> seen;
    for (std::size_t i = 0; i < accounts.size(); ++i) {
        auto code = accounts[i].balance.currency().code();
        if (seen.emplace(code).second) addChoice(currencies, text(code), i + 1);
    }
    currencies.target = self;
    currencies.action = @selector(currencyChanged:);
    [bar addArrangedSubview:currencies];
    [bar addArrangedSubview:button(@"Filters…", self, @selector(filters:))];
    _clear = button(@"Clear", self, @selector(clearFilters:));
    [bar addArrangedSubview:_clear];
    [bar addArrangedSubview:[[NSView alloc] init]];
    _summary = label(@"", 16, NSFontWeightSemibold);
    [bar addArrangedSubview:_summary];
    [body addArrangedSubview:bar];
    fillWidth(bar, body);
    _filterSummary = label(@"", 12);
    _filterSummary.textColor = NSColor.secondaryLabelColor;
    [body addArrangedSubview:_filterSummary];
    fillWidth(_filterSummary, body);

    _outline = [[NSOutlineView alloc] init];
    _outline.identifier = @"expenseTree";
    [_outline setAccessibilityLabel:@"Expense tree"];
    _outline.usesAlternatingRowBackgroundColors = YES;
    _outline.rowHeight = 29;
    _outline.allowsColumnReordering = NO;
    _outline.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    for (NSString *title in @[@"Category, purchase or item", @"Effective tags", @"Amount"]) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:title];
        column.title = title;
        column.width = _outline.tableColumns.count ? 125 : 270;
        [_outline addTableColumn:column];
    }
    _outline.outlineTableColumn = _outline.tableColumns.firstObject;
    _outline.dataSource = self;
    _outline.delegate = self;
    NSScrollView *scroll = [[NSScrollView alloc] init];
    scroll.hasVerticalScroller = YES;
    scroll.hasHorizontalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.borderType = NSBezelBorder;
    scroll.documentView = _outline;
    [body addArrangedSubview:scroll];
    fillWidth(scroll, body);

    NSStackView *actions = stack(NSUserInterfaceLayoutOrientationHorizontal, 6);
    [actions addArrangedSubview:button(@"New category…", self, @selector(newCategory:))];
    _organize = button(@"Organize selection…", self, @selector(organize:));
    [actions addArrangedSubview:_organize];
    [body addArrangedSubview:actions];
    [self reload];
}

- (const ExpenseTree&)tree { return _db->book().expenses(*_currency); }

- (void)currencyChanged:(NSPopUpButton *)popup {
    auto account = AccountId{[popup.selectedItem.representedObject unsignedLongLongValue]};
    _currency = _db->book().account(account).balance.currency();
    [self clearFilters:nil];
}

- (void)clearFilters:(id)sender {
    _filter = {};
    _from.clear();
    _through.clear();
    [self reload];
}

- (void)reload {
    const auto& tree = [self tree];
    _children.clear();
    _amounts.clear();
    bool filtered = _filter != QueryFilter{};
    auto total = tree.total(tree.root_id());
    if (filtered) {
        const auto view = tree.filter_tree(tree.root_id(), _filter);
        for (const auto& row : view->nodes) {
            _amounts.emplace(row.id.value, row.amount_minor_units);
            if (row.id != tree.root_id()) _children[view->nodes[row.parent_index].id.value].push_back(row.id);
        }
        total = Money{view->nodes.empty() ? 0 : view->nodes.front().amount_minor_units, *_currency};
    }
    _summary.stringValue = [NSString stringWithFormat:@"Total  %@", text(money_text(total))];
    _clear.hidden = !filtered;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (_filter.account) [parts addObject:text(_db->book().account(*_filter.account).name)];
    if (_filter.location) [parts addObject:text(_db->book().location(*_filter.location))];
    if (!_filter.tags.empty()) [parts addObject:[@"#" stringByAppendingString:text(tree.tag(_filter.tags.front()).name)]];
    if (!_from.empty()) [parts addObject:[@"From " stringByAppendingString:text(_from)]];
    if (!_through.empty()) [parts addObject:[@"Through " stringByAppendingString:text(_through)]];
    _filterSummary.stringValue = [parts componentsJoinedByString:@"  ·  "];
    _filterSummary.hidden = !filtered;
    [_outline deselectAll:nil];
    [_outline reloadData];
    _organize.enabled = NO;
}

- (void)filters:(id)sender {
    MNForm *form = [[MNForm alloc] initWithTitle:@"Filter expenses" save:@"Apply filters"];
    NSPopUpButton *accounts = [form picker:@"Account" titles:@[@"All accounts"]];
    const auto& book = _db->book();
    for (std::size_t i = 0; i < book.accounts().size(); ++i) {
        if (book.accounts()[i].balance.currency() != *_currency) continue;
        addChoice(accounts, text(book.accounts()[i].name), i + 1);
        if (_filter.account == AccountId{i + 1}) [accounts selectItem:accounts.lastItem];
    }
    NSPopUpButton *tags = [form picker:@"Tag" titles:@[@"All tags"]];
    for (const auto& tag : [self tree].tag_registry().definitions()) {
        addChoice(tags, text(tag.name), tag.id.value);
        if (!_filter.tags.empty() && _filter.tags.front() == tag.id) [tags selectItem:tags.lastItem];
    }
    NSPopUpButton *locations = nil;
    if (!book.locations().empty()) {
        locations = [form picker:@"Location" titles:@[@"All locations"]];
        for (std::size_t i = 0; i < book.locations().size(); ++i) {
            addChoice(locations, text(book.locations()[i]), i + 1);
            if (_filter.location == LocationId{i + 1}) [locations selectItem:locations.lastItem];
        }
    }
    NSTextField *from = [form textField:@"From date (optional)" value:text(_from)];
    NSTextField *through = [form textField:@"Through date (optional)" value:text(_through)];
    from.placeholderString = through.placeholderString = @"YYYY-MM-DD";
    form.submit = ^{
        QueryFilter next;
        if (accounts.selectedItem.representedObject)
            next.account = AccountId{[accounts.selectedItem.representedObject unsignedLongLongValue]};
        if (locations.selectedItem.representedObject)
            next.location = LocationId{[locations.selectedItem.representedObject unsignedLongLongValue]};
        if (tags.selectedItem.representedObject) next.tags.push_back(TagId{[tags.selectedItem.representedObject unsignedLongLongValue]});
        auto start = input(from), end = input(through);
        using namespace std::chrono;
        if (!start.empty() || !end.empty()) next.dates.emplace(start.empty() ? year::min()/January/1 : parse_date(start),
            end.empty() ? year::max()/December/31 : parse_date(end));
        self->_filter = std::move(next);
        self->_from = std::move(start);
        self->_through = std::move(end);
    };
    form.didSave = ^{ [self reload]; };
    [form presentIn:self.view.window];
}

- (const std::vector<NodeId>&)childrenOf:(NSNumber *)item {
    const auto& tree = [self tree];
    const auto id = item ? itemID(item) : tree.root_id();
    if (_filter == QueryFilter{}) return tree.node(id).children;
    static const std::vector<NodeId> empty;
    auto it = _children.find(id.value);
    return it == _children.end() ? empty : it->second;
}

- (NSInteger)outlineView:(NSOutlineView *)view numberOfChildrenOfItem:(id)item { return [self childrenOf:item].size(); }
- (BOOL)outlineView:(NSOutlineView *)view isItemExpandable:(id)item { return ![self childrenOf:item].empty(); }
- (id)outlineView:(NSOutlineView *)view child:(NSInteger)i ofItem:(id)item {
    NSNumber *key = itemKey([self childrenOf:item][i]);
    // NSOutlineView identifies rows by object identity, not by numeric equality.
    if (!_keys[key]) _keys[key] = key;
    return _keys[key];
}

- (NSView *)outlineView:(NSOutlineView *)view viewForTableColumn:(NSTableColumn *)col item:(id)item {
    const auto& tree = [self tree];
    const auto& node = tree.node(itemID(item));
    NSString *value;
    if (col == view.outlineTableColumn) value = text(node.name);
    else if ([col.identifier isEqualToString:@"Amount"]) {
        auto found = _amounts.find(node.id.value);
        value = text(money_text(Money{found == _amounts.end() ? node.amount_minor_units : found->second, *_currency}));
    } else {
        NSMutableArray *names = [NSMutableArray array];
        for (auto tag : tree.effective_tags(node.id)) [names addObject:text(tree.tag(tag).name)];
        value = [names componentsJoinedByString:@", "];
    }
    return tableCell(view, col, value);
}

- (void)outlineViewSelectionDidChange:(NSNotification *)note { _organize.enabled = _outline.selectedRow >= 0; }

- (void)newCategory:(id)sender {
    const auto& tree = [self tree];
    NodeId parent = tree.root_id();
    if (_outline.selectedRow >= 0) {
        const auto& selected = tree.node(itemID([_outline itemAtRow:_outline.selectedRow]));
        if (selected.kind == NodeKind::group) parent = selected.id;
    }
    auto currency = *_currency;
    MNForm *form = [[MNForm alloc] initWithTitle:@"New category" save:@"Create category"];
    NSTextField *name = [form textField:@"Category name" value:@""];
    NSPopUpButton *where = categories(form, tree, parent);
    form.submit = ^{
        const auto title = input(name);
        self->_db->edit("Create category " + title, [&](Book& book) {
            auto hierarchy = book.expenses(currency);
            hierarchy.add_group(itemID(where.selectedItem.representedObject), title);
            book.replace_expenses(std::move(hierarchy));
        });
    };
    form.didSave = ^{ [self reload]; };
    [form presentIn:self.view.window];
}

- (void)organize:(id)sender {
    if (_outline.selectedRow < 0) return;
    const auto& tree = [self tree];
    const auto id = itemID([_outline itemAtRow:_outline.selectedRow]);
    const auto& node = tree.node(id);
    MNForm *form = [[MNForm alloc] initWithTitle:@"Organize selection" save:@"Save"];
    [form.fields addArrangedSubview:label(text(node.name), 15, NSFontWeightSemibold)];
    NSPopUpButton *parent = node.kind == NodeKind::item ? nil : categories(form, tree, node.parent_id, id);
    NSTextField *tag = [form textField:@"Add tag (existing or new)" value:@""];
    NSPopUpButton *remove = nil;
    if (!node.tags.empty()) {
        remove = [form picker:@"Remove an explicit tag" titles:@[@"None"]];
        for (auto t : node.tags) addChoice(remove, text(tree.tag(t).name), t.value);
    }
    const auto currency = *_currency;
    form.submit = ^{
        self->_db->edit("Organize expenses", [&](Book& book) {
            auto hierarchy = book.expenses(currency);
            if (parent) hierarchy.move(id, itemID(parent.selectedItem.representedObject));
            if (remove.selectedItem.representedObject)
                hierarchy.remove_tag(id, TagId{[remove.selectedItem.representedObject unsignedLongLongValue]});
            const auto name = input(tag);
            if (!name.empty()) hierarchy.add_tag(id, hierarchy.create_tag(name));
            book.replace_expenses(std::move(hierarchy));
        });
    };
    form.didSave = ^{ [self reload]; };
    [form presentIn:self.view.window];
}
@end
