#include "moneta/accounting/book.hpp"

#include "moneta/accounting/exchange_rate.hpp"

#include <algorithm>
#include <cctype>
#include <functional>
#include <limits>
#include <queue>
#include <utility>

namespace moneta {
namespace {
// O(1). Domain validation never mutates the book.
void require(bool condition, const char* message) {
    if (!condition) throw std::invalid_argument(message);
}

// O(name bytes) worst case.
void named(std::string_view name) {
    require(std::any_of(name.begin(), name.end(), [](unsigned char c) { return !std::isspace(c); }),
        "Name must contain a non-space character");
}

// O(1): stable, one-based IDs index deques directly.
template<class Records, class Id>
auto& lookup(Records& records, Id id) {
    if (id.value == 0 || id.value > records.size()) throw std::out_of_range("Unknown book ID");
    return records[static_cast<std::size_t>(id.value - 1)];
}

// O(1): fixed-width minor units and currency metadata.
std::int64_t positive(Money amount, const Account& account) {
    require(amount.currency() == account.balance.currency() && amount.minor_units() > 0,
        "Amount must be positive and match account currency and scale");
    return amount.minor_units();
}

// O(1). Cash may be overdrawn; obligations may not cross zero.
void valid_balance(AccountKind kind, Money balance) {
    require(kind != AccountKind::receivable || balance.minor_units() >= 0, "Receivable overpaid");
    require(kind != AccountKind::payable || balance.minor_units() <= 0, "Payable overpaid");
}

// O(1). Shared by scheduled templates and actual postings; balance checks
// belong only to the latter because future repayments can be set up in advance.
void validate_pair(EntryKind kind, const Account& from, const Account& to,
    std::int64_t debit, std::int64_t credit) {
    require(&from != &to && debit < 0 && credit > 0, "Invalid transfer legs");
    const bool same_currency = from.balance.currency() == to.balance.currency();
    if (kind == EntryKind::principal) {
        require((from.kind == AccountKind::cash) != (to.kind == AccountKind::cash)
            && same_currency, "Principal requires cash and a matching obligation");
    } else {
        require(from.kind == AccountKind::cash && to.kind == AccountKind::cash,
            "Transfer requires two cash accounts");
    }
    require(!same_currency || debit == -credit, "Same-currency legs must balance");
}

// O(1). Build a journal entry with no optional legs or links.
LedgerEntry movement(EntryKind kind, Date date, AccountId cash, std::int64_t change) {
    return {kind, date, cash, change, {}, 0, {}, {}, {}, {}};
}

// O(1). Split the product before multiplying to retain cent precision and
// detect overflow without floating point or a compiler-specific wide integer.
std::int64_t scaled_amount(std::uint64_t amount, std::uint64_t factor, std::uint32_t divisor) {
    const auto maximum = static_cast<std::uint64_t>(std::numeric_limits<std::int64_t>::max());
    const auto whole = amount / divisor;
    if (whole && factor > maximum / whole) throw std::overflow_error("Amount exceeds Money range");
    const auto rem = amount % divisor;
    // Each remainder is < 2^32. The rounded fraction is at most factor.
    const auto fraction = rem * (factor / divisor)
        + (rem * (factor % divisor) + divisor / 2) / divisor;
    if (fraction > maximum - whole * factor) throw std::overflow_error("Amount exceeds Money range");
    return static_cast<std::int64_t>(whole * factor + fraction);
}

// O(1). Use calendar arithmetic, not a day-by-day search for the next date.
std::optional<Date> following(const Schedule& schedule, Date current) {
    using namespace std::chrono;
    if (schedule.frequency == Frequency::daily || schedule.frequency == Frequency::weekly) {
        const auto next = sys_days{current} + days{schedule.frequency == Frequency::daily ? 1 : 7};
        if (next > sys_days{year::max()/December/31}) return {};
        return Date{next};
    }
    const int months_to_add = schedule.frequency == Frequency::monthly ? 1 : 12;
    auto month = current.year()/current.month() + months{months_to_add};
    if (month.year() < current.year() || !month.ok()) return {};
    const auto last_day = (month/last).day();
    return month/std::min(schedule.first.day(), last_day);
}
} // namespace

// O(1), checked integer conversion.
Money ExchangeRate::convert(Money amount) const {
    require(amount.currency() == source && amount.minor_units() >= 0, "Invalid source amount");
    require(target_units && source_units, "Exchange rate legs must be positive");
    return Money{scaled_amount(amount.minor_units(), target_units, source_units), target};
}

// Each lookup below is O(1), without copying names or records.
const Account& Book::account(AccountId id) const { return lookup(accounts_, id); }
const Investment& Book::investment(InvestmentId id) const { return lookup(investments_, id); }
const Schedule& Book::schedule(ScheduleId id) const { return lookup(schedules_, id); }
const std::string& Book::location(LocationId id) const { return lookup(locations_, id); }
const LedgerEntry& Book::entry(LedgerEntryId id) const { return lookup(entries_, id); }

// O(log C) for C currency trees.
const ExpenseTree& Book::expenses(Currency currency) const {
    const auto it = trees_.find(currency.code());
    if (it == trees_.end() || it->second.currency() != currency)
        throw std::out_of_range("Unknown book currency or scale");
    return it->second;
}

// O(name bytes + log C); create a tree only for a new currency.
AccountId Book::open_account(std::string name, Currency currency, AccountKind kind) {
    named(name);
    require(kind == AccountKind::cash || kind == AccountKind::receivable || kind == AccountKind::payable,
        "Invalid account kind");
    auto [tree, inserted] = trees_.try_emplace(std::string(currency.code()), currency);
    require(tree->second.currency() == currency, "Conflicting scale for currency");
    try {
        accounts_.push_back({std::move(name), kind, Money{0, currency}});
    } catch (...) {
        if (inserted) trees_.erase(tree);
        throw;
    }
    return AccountId{accounts_.size()};
}

// O(name bytes); amortized constant-time append.
LocationId Book::add_location(std::string name) {
    named(name);
    locations_.push_back(std::move(name));
    return LocationId{locations_.size()};
}

// O(1 + description bytes); creating a receipt additionally costs O(log C + h
// + tag normalization), amortized/expected. Validate both legs before appending.
// Only scalar, nonthrowing updates follow
// a successful journal/tree append. Principal and transfers never count as income.
LedgerEntryId Book::post(LedgerEntry record, NodeId parent, std::vector<TagId> tags, bool replay) {
    require(record.date.ok(), "Invalid posting date");
    auto& first = lookup(accounts_, record.account);
    const auto currency = first.balance.currency();
    Account* second = record.other.value ? &lookup(accounts_, record.other) : nullptr;
    const bool paired = record.kind == EntryKind::transfer || record.kind == EntryKind::principal;
    require(paired == (second != nullptr) && (paired || record.other_change == 0), "Invalid cash legs");
    require(record.kind == EntryKind::principal || record.kind == EntryKind::opening ||
        first.kind == AccountKind::cash, "Cash account required");
    if (record.location) {
        (void)location(*record.location);
        require(creates_receipt(record.kind), "Location requires an expense");
    }
    require((record.investment.value != 0) ==
        (record.kind == EntryKind::invest || record.kind == EntryKind::redeem), "Invalid investment link");
    const bool needs_purchase_id = replay && creates_receipt(record.kind);
    require((record.purchase.value != 0) == needs_purchase_id,
        "Invalid purchase link");
    Investment* holding = nullptr;
    switch (record.kind) {
    case EntryKind::opening:
        require(!first.last_entry.value, "Opening must be the first account activity");
        break;
    case EntryKind::expense:
    case EntryKind::subscription:
    case EntryKind::income:
        named(record.description);
        require(record.kind == EntryKind::income ? record.change > 0 : record.change <= 0, "Invalid amount");
        break;
    case EntryKind::transfer:
    case EntryKind::principal:
        validate_pair(record.kind, first, *second, record.change, record.other_change);
        break;
    case EntryKind::invest:
    case EntryKind::redeem: {
        holding = &lookup(investments_, record.investment);
        require(holding->settlement == record.account && !holding->redeemed, "Invalid investment settlement");
        if (record.kind == EntryKind::invest) {
            require(record.date == holding->start && record.change == -holding->principal.minor_units(),
                "Invalid investment funding");
        } else {
            const auto proceeds = holding->principal + interest(record.investment, record.date);
            require(record.change == proceeds.minor_units(), "Invalid redemption proceeds");
        }
        break;
    }
    default: throw std::invalid_argument("Unknown ledger entry kind");
    }
    require(record.change != std::numeric_limits<std::int64_t>::min() || record.kind == EntryKind::opening,
        "Unrepresentable posting magnitude");
    const Money balance = first.balance + Money{record.change, currency};
    valid_balance(first.kind, balance);
    auto other_balance = second ? second->balance + Money{record.other_change, second->balance.currency()} : balance;
    if (second) valid_balance(second->kind, other_balance);
    const LedgerEntryId id{entries_.size() + 1};
    entries_.push_back(std::move(record));
    auto& saved = entries_.back();
    if (creates_receipt(saved.kind) && !replay) {
        try {
            auto& tree = trees_.at(std::string(currency.code()));
            saved.purchase = tree.add_expense(parent, saved.description,
                {Money{-saved.change, currency}, saved.date, saved.account, id, saved.location, {}, {}},
                std::move(tags));
        } catch (...) { entries_.pop_back(); throw; }
    }
    first.balance = balance;
    first.last_entry = id;
    if (second) {
        second->balance = other_balance;
        second->last_entry = id;
    }
    if (saved.kind == EntryKind::redeem) holding->redeemed = saved.date;
    return id;
}

// O(1) amortized.
LedgerEntryId Book::opening(AccountId id, Money amount, Date date) {
    require(account(id).balance.currency() == amount.currency(), "Opening currency mismatch");
    return post(movement(EntryKind::opening, date, id, amount.minor_units()));
}

// O(description bytes).
LedgerEntryId Book::income(AccountId cash, Money amount, Date date, std::string description) {
    auto record = movement(EntryKind::income, date, cash, positive(amount, account(cash)));
    record.description = std::move(description);
    return post(std::move(record));
}

// Each receipt path costs O(log C + h + t log(t+1) + text) expected/amortized.
LedgerEntryId Book::spend(AccountId cash, Money amount, Date date, std::string description,
    std::optional<LocationId> location, NodeId parent, std::vector<TagId> tags) {
    return post_expense(EntryKind::expense, cash, amount, date, std::move(description), location,
        parent, std::move(tags));
}

LedgerEntryId Book::subscription(AccountId cash, Money amount, Date date, std::string description,
    std::optional<LocationId> location, NodeId parent, std::vector<TagId> tags) {
    return post_expense(EntryKind::subscription, cash, amount, date, std::move(description), location,
        parent, std::move(tags));
}

LedgerEntryId Book::post_expense(EntryKind kind, AccountId cash, Money amount, Date date, std::string description,
    std::optional<LocationId> location, NodeId parent, std::vector<TagId> tags) {
    require(amount.currency() == account(cash).balance.currency() && amount.minor_units() >= 0,
        "Invalid expense amount or currency");
    auto record = movement(kind, date, cash, -amount.minor_units());
    record.description = std::move(description);
    record.location = location;
    return post(std::move(record), parent, std::move(tags));
}

// O(1) after receiving the description: one posting, two checked legs.
LedgerEntryId Book::transfer(AccountId from, AccountId to, Money paid, Money received, Date date,
    std::string description) {
    auto record = movement(EntryKind::transfer, date, from, -positive(paid, account(from)));
    record.other = to;
    record.other_change = positive(received, account(to));
    record.description = std::move(description);
    return post(std::move(record));
}

// O(1) after receiving the description.
LedgerEntryId Book::principal(AccountId from, AccountId to, Money amount, Date date, std::string description) {
    auto record = movement(EntryKind::principal, date, from, -positive(amount, account(from)));
    record.other = to;
    record.other_change = positive(amount, account(to));
    record.description = std::move(description);
    return post(std::move(record));
}

// O(name bytes) amortized. Each contribution opens an independently redeemable lot.
InvestmentId Book::invest(AccountId cash, Money amount, std::uint32_t rate, Date date, std::string name) {
    const auto debit = -positive(amount, account(cash));
    named(name);
    investments_.push_back({std::move(name), cash, amount, rate, date, {}});
    InvestmentId id{investments_.size()};
    auto record = movement(EntryKind::invest, date, cash, debit);
    record.investment = id;
    try { post(std::move(record)); }
    catch (...) { investments_.pop_back(); throw; }
    return id;
}

// O(1) regardless of the holding period.
Money Book::interest(InvestmentId id, Date as_of) const {
    const auto& holding = investment(id);
    require(as_of.ok() && as_of >= holding.start, "Interest date precedes investment or is invalid");
    if (holding.redeemed) as_of = std::min(as_of, *holding.redeemed);
    const auto days = (std::chrono::sys_days{as_of} - std::chrono::sys_days{holding.start}).count();
    return Money{scaled_amount(holding.principal.minor_units(), static_cast<std::uint64_t>(holding.annual_basis_points) * days, 365 * 10000),
        holding.principal.currency()};
}

// O(1) amortized; quote and settle one lot.
LedgerEntryId Book::redeem(InvestmentId id, Date date) {
    const auto& holding = investment(id);
    const auto proceeds = holding.principal + interest(id, date);
    auto record = movement(EntryKind::redeem, date, holding.settlement, proceeds.minor_units());
    record.investment = id;
    return post(std::move(record));
}

// O(log C) + the split's subtree/tag work. A split preserves the posted amount,
// so no balance adjustment or full-tree copy and reconciliation are necessary.
std::vector<NodeId> Book::split_receipt(LedgerEntryId payment, NodeId item, std::vector<ExpenseSplit> parts) {
    const auto& posting = entry(payment);
    require(creates_receipt(posting.kind), "This posting has no receipt");
    const auto currency = account(posting.account).balance.currency();
    auto& tree = trees_.at(std::string(currency.code()));
    require(tree.node(item).transaction_id == posting.purchase, "Item belongs to another receipt");
    return tree.split(item, std::move(parts));
}

// O(purchases + log currencies). Counts and unique IDs reject duplicates,
// orphan purchases, deleted linked nodes, and changes to posted financial facts.
void Book::validate_tree(const ExpenseTree& tree, std::size_t expected) const {
    (void)expenses(tree.currency());
    require(tree.transaction_count() == expected, "Incorrect number of posted purchases");
    for (const auto& [id, purchase] : tree.expenses_) {
        require(purchase.ledger_entry_id.has_value(), "Unposted expense");
        const auto& record = entry(*purchase.ledger_entry_id);
        require(creates_receipt(record.kind) && record.purchase.value == id
            && tree.currency() == account(record.account).balance.currency()
            && purchase.amount.minor_units() == -record.change && purchase.date == record.date
            && purchase.account_id == record.account && purchase.location_id == record.location,
            "Expense disagrees with journal");
    }
}

// O(purchases + log C + old tree storage reclaimed).
void Book::replace_expenses(ExpenseTree tree) {
    auto& existing = trees_.at(std::string(tree.currency().code()));
    validate_tree(tree, existing.transaction_count());
    existing.replace_validated(std::move(tree));
}

// O(book size + n log n + T log T + references/text) for n nodes and T tags.
// Full candidate copy and one sorted snapshot make this an atomic bulk import.
// Ordinary postings never take this path or copy the book.
void Book::import_expenses(const ExpenseTree& tree) {
    const auto& current = expenses(tree.currency());
    require(current.size() == 1 && current.tag_registry().size() == 0 &&
        current.revision() == 1, "Import requires a fresh currency tree");
    Book staged = *this;
    auto snapshot = tree.snapshot();
    for (auto& item : snapshot.expenses) {
        auto& metadata = item.expense;
        require(account(metadata.account_id).balance.currency() == tree.currency(),
            "Imported purchase currency disagrees with account");
        auto record = movement(EntryKind::expense, metadata.date, metadata.account_id,
            -metadata.amount.minor_units());
        record.description = tree.node(item.id).name;
        record.location = metadata.location_id;
        record.purchase = item.id;
        metadata.ledger_entry_id = staged.post(std::move(record), {}, {}, true);
    }
    staged.trees_.at(std::string(tree.currency().code())) = ExpenseTree::from_snapshot(std::move(snapshot));
    // Swapping the independently prepared state cannot partially assign it.
    accounts_.swap(staged.accounts_);
    entries_.swap(staged.entries_);
    trees_.swap(staged.trees_);
}

// Leaf query + O(k log(g+1)) for k matching leaves and g distinct locations.
std::map<std::optional<LocationId>, Money> Book::spending_by_location(
    Currency currency, NodeId scope, const QueryFilter& filter) const {
    const auto& tree = expenses(currency);
    std::map<std::optional<LocationId>, Money> totals;
    for (auto leaf : tree.matching_leaves(scope, filter)) {
        const auto& node = tree.node(leaf);
        const auto key = tree.expense(node.transaction_id).location_id;
        auto [it, inserted] = totals.try_emplace(key, 0, currency);
        it->second = it->second + Money{node.amount_minor_units, currency};
    }
    return totals;
}

// O(J) time and O(1) space; include only realized interest on redemption.
Money Book::income_total(AccountId cash, DateRange dates) const {
    const auto& source = account(cash);
    Money sum{0, source.balance.currency()};
    for (const auto& record : entries_) {
        if (record.account != cash || !dates.contains(record.date)) continue;
        if (record.kind == EntryKind::income) sum = sum + Money{record.change, sum.currency()};
        if (record.kind == EntryKind::redeem) sum = sum + interest(record.investment, record.date);
    }
    return sum;
}

// O(description bytes); template validation touches at most two accounts.
ScheduleId Book::add_schedule(EntryKind kind, AccountId source, Money amount, std::string description,
    Date first, Frequency frequency, std::optional<LocationId> place, ScheduleTerms terms) {
    named(description);
    require(first.ok() && frequency >= Frequency::daily && frequency <= Frequency::yearly, "Invalid recurrence");
    const auto& from = account(source);
    const auto units = positive(amount, from);
    const bool paired = kind == EntryKind::transfer || kind == EntryKind::principal;
    require(paired == (terms.destination.value != 0), "Only transfers and principal require a destination");
    require(kind == EntryKind::transfer || !terms.received, "Only transfers take a settlement amount");
    require(kind == EntryKind::invest || !terms.annual_basis_points, "Only investments take an interest rate");
    if (paired) {
        const auto& to = account(terms.destination);
        const auto received = terms.received.value_or(amount);
        validate_pair(kind, from, to, -units, positive(received, to));
        if (kind == EntryKind::transfer) terms.received = received;
    } else {
        require(creates_receipt(kind) || kind == EntryKind::income || kind == EntryKind::invest,
            "Unsupported schedule kind");
        require(from.kind == AccountKind::cash, "Schedule requires a cash account");
    }
    if (place) {
        require(creates_receipt(kind), "Only expenses have locations");
        (void)location(*place);
    }
    schedules_.push_back({kind, source, amount, std::move(description), first, frequency, place, first, terms});
    return ScheduleId{schedules_.size()};
}

// O(1); past journal entries remain untouched.
void Book::cancel(ScheduleId id) { lookup(schedules_, id).next.reset(); }

// One normal posting plus O(1) calendar work. Advance only after both cash
// legs, the receipt, or the new investment lot have committed successfully.
void Book::post_next(Schedule& item) {
    const auto due = *item.next;
    const auto next = following(item, due);
    switch (item.kind) {
    case EntryKind::expense:
    case EntryKind::subscription:
        post_expense(item.kind, item.account, item.amount, due, item.description, item.location, NodeId{1}, {});
        break;
    case EntryKind::income:
        income(item.account, item.amount, due, item.description);
        break;
    case EntryKind::transfer:
        transfer(item.account, item.terms.destination, item.amount, *item.terms.received, due, item.description);
        break;
    case EntryKind::principal:
        principal(item.account, item.terms.destination, item.amount, due, item.description);
        break;
    case EntryKind::invest:
        invest(item.account, item.amount, item.terms.annual_basis_points, due, item.description);
        break;
    default: throw std::logic_error("Invalid registered schedule");
    }
    item.next = next;
}

// O(K) calendar work plus K posting costs; O(1) scheduler space.
std::size_t Book::run_due(ScheduleId id, Date through, std::size_t limit) {
    require(through.ok(), "Invalid cutoff");
    auto& item = lookup(schedules_, id);
    std::size_t count = 0;
    while (count < limit && item.next && *item.next <= through) {
        post_next(item);
        ++count;
    }
    return count;
}

// O(S + K log(D+1)) plus posting costs; O(D) temporary space. Heapify just
// the due schedules once rather than rescanning every schedule after each post.
std::size_t Book::run_due(Date through, std::size_t limit) {
    require(through.ok(), "Invalid cutoff");
    if (!limit) return 0;
    using Due = std::pair<Date, ScheduleId>;
    std::vector<Due> due;
    for (std::size_t i = 0; i < schedules_.size(); ++i) {
        const auto next = schedules_[i].next;
        if (next && *next <= through) due.emplace_back(*next, ScheduleId{i + 1});
    }
    std::priority_queue<Due, std::vector<Due>, std::greater<>> queue{std::greater<>{}, std::move(due)};
    std::size_t count = 0;
    while (count < limit && !queue.empty()) {
        const auto id = queue.top().second;
        queue.pop();
        auto& item = lookup(schedules_, id);
        post_next(item);
        ++count;
        if (item.next && *item.next <= through) queue.emplace(*item.next, id);
    }
    return count;
}
} // namespace moneta
