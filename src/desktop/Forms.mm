#import "Forms.h"

using namespace moneta;
using namespace moneta::ui;

namespace desktop {
NSString *accountKind(AccountKind kind) {
    switch (kind) {
    case AccountKind::cash: return @"Cash";
    case AccountKind::receivable: return @"Receivable";
    case AccountKind::payable: return @"Payable";
    }
}

NSString *entryKind(EntryKind kind) {
    switch (kind) {
    case EntryKind::opening: return @"Opening balance";
    case EntryKind::income: return @"Income";
    case EntryKind::expense: return @"Expense";
    case EntryKind::transfer: return @"Transfer";
    case EntryKind::principal: return @"Debt principal";
    case EntryKind::invest: return @"Investment";
    case EntryKind::redeem: return @"Redemption";
    case EntryKind::subscription: return @"Subscription";
    }
}

NSString *frequencyName(Frequency frequency) {
    switch (frequency) {
    case Frequency::daily: return @"Daily";
    case Frequency::weekly: return @"Weekly";
    case Frequency::monthly: return @"Monthly";
    case Frequency::yearly: return @"Yearly";
    }
}

static NSTextField *dateField(MNForm *form, NSString *caption) {
    NSTextField *date = [form textField:caption value:text(date_text(today()))];
    date.placeholderString = @"YYYY-MM-DD";
    date.identifier = @"date";
    return date;
}

MNForm *accountForm(BookDatabase& db) {
    MNForm *form = [[MNForm alloc] initWithTitle:@"New account" save:@"Create account"];
    NSTextField *name = [form textField:@"Account name" value:@""];
    name.identifier = @"name";
    name.placeholderString = @"e.g. Checking";
    NSPopUpButton *kind = [form picker:@"Account type"
        titles:@[@"Cash or bank", @"Receivable — owed to you", @"Payable — you owe"]];
    NSTextField *code = [form textField:@"Currency code" value:@"INR"];
    NSTextField *scale = [form textField:@"Decimal places" value:@"2"];
    NSTextField *opening = [form textField:@"Opening balance" value:@"0"];
    opening.identifier = @"opening";
    NSTextField *date = dateField(form, @"Opening date");
    form.submit = ^{
        const auto precision = number<unsigned>(input(scale), "Enter a currency precision between 0 and 9");
        if (precision > 9) throw std::invalid_argument("Decimal places must be between 0 and 9");
        Currency currency{input(code), static_cast<std::uint8_t>(precision)};
        auto amount = parse_money(input(opening), currency);
        auto day = parse_date(input(date));
        auto title = input(name);
        db.edit("Open " + title, [&](Book& book) {
            auto id = book.open_account(title, currency, static_cast<AccountKind>(kind.indexOfSelectedItem));
            if (amount.minor_units()) book.opening(id, amount, day);
        });
    };
    return form;
}

static void addAccount(NSPopUpButton *picker, const Book& book, AccountId id) {
    const auto& account = book.account(id);
    [picker addItemWithTitle:[NSString stringWithFormat:@"%@ · %@  (#%llu)",
        text(account.name), text(account.balance.currency().code()), id.value]];
    picker.lastItem.tag = static_cast<NSInteger>(id.value);
}

static AccountId selectedAccount(NSPopUpButton *picker) {
    if (!picker.selectedItem) throw std::invalid_argument("Select an eligible account first");
    return AccountId{static_cast<std::uint64_t>(picker.selectedItem.tag)};
}

} // namespace desktop
using namespace desktop;

@interface MNPaymentForm : MNForm
- (instancetype)initWithDatabase:(BookDatabase&)db recurring:(BOOL)recurring
    initialKind:(EntryKind)initialKind onPost:(void (^)(std::size_t))onPost;
@end

@implementation MNPaymentForm {
    BookDatabase *_db;
    NSPopUpButton *_kind, *_source, *_destination, *_frequency;
    NSTextField *_name, *_amount, *_received, *_rate, *_date;
    NSTextField *_amountLabel, *_receivedLabel;
}

- (instancetype)initWithDatabase:(BookDatabase&)db recurring:(BOOL)recurring
    initialKind:(EntryKind)initialKind onPost:(void (^)(std::size_t))onPost {
    if (!(self = [super initWithTitle:recurring ? @"New schedule" : @"Record transaction"
        save:recurring ? @"Create schedule" : @"Record"])) return nil;
    _db = &db;
    _kind = [self picker:@"Transaction type" titles:@[]];
    for (auto kind : {EntryKind::expense, EntryKind::income, EntryKind::subscription, EntryKind::transfer,
            EntryKind::principal, EntryKind::invest}) {
        [_kind addItemWithTitle:entryKind(kind)];
        _kind.lastItem.tag = static_cast<NSInteger>(kind);
    }
    _kind.identifier = @"kind";
    [_kind selectItemWithTag:static_cast<NSInteger>(initialKind)];
    _kind.target = self;
    _kind.action = @selector(updateAccounts:);
    _name = [self textField:@"Description" value:@""];
    _name.identifier = @"description";
    _source = [self picker:@"From / posting account" titles:@[]];
    _source.target = self;
    _source.action = @selector(updateDestinations:);
    _destination = [self picker:@"To account" titles:@[]];
    _destination.target = self;
    _destination.action = @selector(updateAmounts:);
    _amount = [NSTextField textFieldWithString:@""];
    _amount.identifier = @"amount";
    _amountLabel = (NSTextField *)[self addField:@"Amount" control:_amount].arrangedSubviews.firstObject;
    _received = [NSTextField textFieldWithString:@""];
    _receivedLabel = (NSTextField *)[self addField:@"Amount received" control:_received].arrangedSubviews.firstObject;
    _rate = [self textField:@"Annual rate in basis points (525 = 5.25%)" value:@"0"];
    _date = dateField(self, recurring ? @"First due date" : @"Posting date");
    if (recurring) {
        _frequency = [self picker:@"Repeat" titles:@[frequencyName(Frequency::daily), frequencyName(Frequency::weekly),
            frequencyName(Frequency::monthly), frequencyName(Frequency::yearly)]];
        [_frequency selectItemAtIndex:static_cast<NSInteger>(Frequency::monthly)];
    }
    [self updateAccounts:nil];
    __weak MNPaymentForm *weakForm = self;
    self.submit = ^{ [weakForm record:onPost]; };
    return self;
}

- (EntryKind)kind { return static_cast<EntryKind>(_kind.selectedItem.tag); }

- (void)updateAccounts:(id)sender {
    NSInteger previous = _source.selectedItem.tag;
    [_source removeAllItems];
    const Book& book = _db->book();
    for (std::size_t i = 0; i < book.accounts().size(); ++i) {
        if (self.kind == EntryKind::principal || book.accounts()[i].kind == AccountKind::cash)
            addAccount(_source, book, AccountId{i + 1});
    }
    [_source selectItemWithTag:previous];
    [self updateDestinations:nil];
}

- (void)updateDestinations:(id)sender {
    const auto kind = self.kind;
    const bool paired = kind == EntryKind::transfer || kind == EntryKind::principal;
    _destination.superview.hidden = !paired;
    _rate.superview.hidden = kind != EntryKind::invest;
    NSInteger previous = _destination.selectedItem.tag;
    [_destination removeAllItems];
    if (paired && _source.selectedItem) {
        const auto& book = _db->book();
        const auto from = selectedAccount(_source);
        const auto& source = book.account(from);
        for (std::size_t i = 0; i < book.accounts().size(); ++i) {
            const auto& other = book.accounts()[i];
            const bool allowed = kind == EntryKind::transfer ? other.kind == AccountKind::cash :
                (other.kind == AccountKind::cash) != (source.kind == AccountKind::cash)
                    && source.balance.currency() == other.balance.currency();
            if (i + 1 != from.value && allowed) addAccount(_destination, book, AccountId{i + 1});
        }
        [_destination selectItemWithTag:previous];
    }
    [self updateAmounts:nil];
}

- (void)updateAmounts:(id)sender {
    const auto& book = _db->book();
    _received.superview.hidden = YES;
    _amountLabel.stringValue = @"Amount";
    if (!_source.selectedItem) return;
    const auto currency = book.account(selectedAccount(_source)).balance.currency();
    _amountLabel.stringValue = [NSString stringWithFormat:@"Amount (%@)", text(currency.code())];
    if (self.kind != EntryKind::transfer || !_destination.selectedItem) return;
    const auto target = book.account(selectedAccount(_destination)).balance.currency();
    if (currency != target) {
        _received.superview.hidden = NO;
        _receivedLabel.stringValue = [NSString stringWithFormat:@"Amount received (%@)", text(target.code())];
    }
}

- (void)record:(void (^)(std::size_t))onPost {
    const auto kind = self.kind;
    const auto source = selectedAccount(_source);
    const auto& book = _db->book();
    const auto currency = book.account(source).balance.currency();
    const auto amount = parse_money(input(_amount), currency);
    ScheduleTerms terms;
    if (kind == EntryKind::transfer || kind == EntryKind::principal) {
        terms.destination = selectedAccount(_destination);
        if (kind == EntryKind::transfer) {
            const auto target = book.account(terms.destination).balance.currency();
            terms.received = currency == target ? amount : parse_money(input(_received), target);
        }
    }
    if (kind == EntryKind::invest)
        terms.annual_basis_points = number<std::uint32_t>(input(_rate), "Enter whole, nonnegative basis points");
    Payment p{kind, source, amount, parse_date(input(_date)), input(_name), terms};
    if (_frequency) {
        const auto frequency = static_cast<Frequency>(_frequency.indexOfSelectedItem);
        const auto result = p.schedule(*_db, frequency, today());
        onPost(result.second);
    } else {
        p.record(*_db);
    }
}
@end

// Each split line has a separate amount field; labels may contain arbitrary
// punctuation and amounts never pass through a floating-point formatter.
@interface MNSplitForm : MNForm
- (instancetype)initWithDatabase:(BookDatabase&)db payment:(LedgerEntryId)payment item:(NodeId)item;
@end

@implementation MNSplitForm {
    NSStackView *_lines;
}
- (instancetype)initWithDatabase:(BookDatabase&)db payment:(LedgerEntryId)payment item:(NodeId)item {
    if (!(self = [super initWithTitle:@"Split receipt item" save:@"Save split"])) return nil;
    const auto& entry = db.book().entry(payment);
    const auto currency = db.book().account(entry.account).balance.currency();
    const auto& node = db.book().expenses(currency).node(item);
    NSString *summary = [NSString stringWithFormat:@"%@ · %@", text(node.name),
        text(money_text(Money{node.amount_minor_units, currency}))];
    [self.fields addArrangedSubview:label(summary, 14, NSFontWeightMedium)];
    _lines = stack(NSUserInterfaceLayoutOrientationVertical, 6);
    [self addField:@"Components (name and amount)" control:_lines];
    [self addLine:nil];
    [self addLine:nil];
    [self.fields addArrangedSubview:button(@"Add component", self, @selector(addLine:))];
    NSStackView *lines = _lines;
    self.submit = ^{
        std::vector<ExpenseSplit> parts;
        for (NSStackView *row in lines.arrangedSubviews) {
            const auto name = input((NSTextField *)row.arrangedSubviews[0]);
            const auto value = input((NSTextField *)row.arrangedSubviews[1]);
            if (name.empty() && value.empty()) continue;
            parts.push_back({name, parse_money(value, currency), {}, {}});
        }
        db.edit("Split receipt", [&](Book& b) { b.split_receipt(payment, item, std::move(parts)); });
    };
    return self;
}

- (void)addLine:(id)sender {
    NSStackView *line = stack(NSUserInterfaceLayoutOrientationHorizontal, 6);
    NSTextField *name = [NSTextField textFieldWithString:@""];
    name.placeholderString = @"Component";
    [name setAccessibilityLabel:@"Component name"];
    NSTextField *amount = [NSTextField textFieldWithString:@""];
    amount.placeholderString = @"Amount";
    [amount setAccessibilityLabel:@"Component amount"];
    [amount.widthAnchor constraintEqualToConstant:110].active = YES;
    [line addArrangedSubview:name];
    [line addArrangedSubview:amount];
    [_lines addArrangedSubview:line];
    fillWidth(line, _lines);
    if (sender) {
        [self.window makeFirstResponder:name];
        [line scrollRectToVisible:line.bounds];
    }
}
@end

namespace desktop {
MNForm *paymentForm(BookDatabase& db, bool recurring, EntryKind initialKind, void (^onPost)(std::size_t)) {
    return [[MNPaymentForm alloc] initWithDatabase:db recurring:recurring initialKind:initialKind onPost:onPost];
}

MNForm *dueForm(BookDatabase& db, ScheduleId selected, void (^onPost)(std::size_t)) {
    MNForm *form = [[MNForm alloc] initWithTitle:@"Post due payments" save:@"Post payments"];
    NSPopUpButton *scope = [form picker:@"Schedule" titles:@[@"All active schedules"]];
    std::size_t id = 0;
    for (const auto& s : db.book().schedules()) {
        ++id;
        if (!s.next) continue;
        [scope addItemWithTitle:[NSString stringWithFormat:@"%@  (#%zu)", text(s.description), id]];
        scope.lastItem.tag = static_cast<NSInteger>(id);
    }
    [scope selectItemWithTag:static_cast<NSInteger>(selected.value)];
    NSTextField *date = dateField(form, @"Through date (inclusive)");
    form.submit = ^{
        std::optional<ScheduleId> only;
        if (scope.selectedItem.tag) only = ScheduleId{static_cast<std::uint64_t>(scope.selectedItem.tag)};
        onPost(post_due(db, parse_date(input(date)), only));
    };
    return form;
}

MNForm *stopForm(BookDatabase& db, ScheduleId id) {
    MNForm *form = [[MNForm alloc] initWithTitle:@"Stop schedule?" save:@"Stop schedule"];
    NSString *message = [NSString stringWithFormat:@"Stop future postings for “%@”? Existing payments stay in the journal.",
        text(db.book().schedule(id).description)];
    NSTextField *summary = [NSTextField wrappingLabelWithString:message];
    [form.fields addArrangedSubview:summary];
    fillWidth(summary, form.fields);
    form.submit = ^{ db.edit("Stop schedule", [&](Book& b) { b.cancel(id); }); };
    return form;
}

MNForm *redeemForm(BookDatabase& db, InvestmentId id) {
    MNForm *form = [[MNForm alloc] initWithTitle:@"Redeem investment" save:@"Redeem"];
    const auto& lot = db.book().investment(id);
    NSString *summary = [NSString stringWithFormat:@"%@ · %@ principal", text(lot.name), text(money_text(lot.principal))];
    [form.fields addArrangedSubview:label(summary, 14, NSFontWeightMedium)];
    NSTextField *date = dateField(form, @"Redemption date");
    form.submit = ^{
        const auto day = parse_date(input(date));
        db.edit("Redeem investment", [&](Book& b) { b.redeem(id, day); });
    };
    return form;
}

MNForm *splitForm(BookDatabase& db, LedgerEntryId payment, NodeId item) {
    return [[MNSplitForm alloc] initWithDatabase:db payment:payment item:item];
}
} // namespace desktop
