#include "book_actions.hpp"

#include <algorithm>
#include <iostream>
#include <iterator>

namespace {
using namespace moneta;
using namespace moneta::ui;

struct EndOfInput {};
struct Back {};

// O(B) for B bytes typed. Collect form input before entering a database
// transaction, so a person at a prompt never holds the SQLite writer lock.
std::string ask(std::string_view label, std::string_view fallback = {}) {
    std::cout << label;
    if (!fallback.empty()) std::cout << " [" << fallback << ']';
    std::cout << ": " << std::flush;
    std::string line;
    if (!std::getline(std::cin, line)) throw EndOfInput{};
    const auto start = line.find_first_not_of(" \t\r");
    if (start == line.npos) return std::string{fallback};
    line = line.substr(start, line.find_last_not_of(" \t\r") - start + 1);
    if (line == ":back") throw Back{};
    return line;
}

Date ask_date(std::string_view label) {
    return parse_date(ask(label, date_text(today())));
}

Money ask_money(std::string_view label, Currency currency, std::string_view fallback = {}) {
    return parse_money(ask(std::string{label} + " (" + std::string{currency.code()} + ")", fallback), currency);
}

// O(1): fixed menus, indexed in the order of the domain enums.
constexpr std::string_view account_names[] = {"cash", "receivable", "payable"};
constexpr std::string_view entry_names[] = {"opening", "income", "expense", "transfer", "debt", "invest", "redeem", "subscription"};
constexpr std::string_view frequencies[] = {"daily", "weekly", "monthly", "yearly"};

template<class Enum, std::size_t N>
Enum choice(std::string_view text, const std::string_view (&names)[N]) {
    const auto found = std::find(std::begin(names), std::end(names), text);
    if (found == std::end(names)) throw std::invalid_argument("Choose one of the listed options");
    return static_cast<Enum>(found - std::begin(names));
}

// O(A + output bytes) for A accounts.
void accounts(const Book& book) {
    if (book.accounts().empty()) std::cout << "No accounts. Use 'new' to open one.\n";
    std::size_t id = 0;
    for (const auto& a : book.accounts())
        std::cout << '#' << ++id << "  " << a.name << " (" << account_names[int(a.kind)] << "): "
                  << money_text(a.balance) << '\n';
}

// O(input bytes + log currencies) in memory, plus one durable edit.
void new_account(BookDatabase& db) {
    const auto name = ask("Account name");
    const auto kind = choice<AccountKind>(ask("Type (cash / payable = you owe / receivable = owed to you)", "cash"), account_names);
    const auto code = ask("Currency code", "INR");
    const auto scale = number<unsigned>(ask("Decimal places (INR 2, JPY 0, KWD 3)", "2"), "Invalid currency scale");
    if (scale > 9) throw std::invalid_argument("Decimal places must be between 0 and 9");
    const Currency currency{code, static_cast<std::uint8_t>(scale)};
    const auto balance = ask_money("Opening balance (negative for money you owe)", currency, "0");
    const auto date = balance.minor_units() ? ask_date("Opening date") : today();
    AccountId id;
    db.edit("Open " + name, [&](Book& b) {
        id = b.open_account(name, currency, kind);
        if (balance.minor_units()) b.opening(id, balance, date);
    });
    std::cout << "Opened account #" << id.value << ".\n";
}

// O(B) input and O(1) validation.
AccountId ask_account(const Book& book, std::string_view label) {
    const AccountId id{number<std::uint64_t>(ask(label), "Enter an account ID")};
    if (!id.value || id.value > book.accounts().size()) throw std::invalid_argument("Unknown account ID");
    return id;
}

// O(1) feedback; an explicit cap keeps a long offline backlog from freezing the UI.
void posted(std::size_t count) {
    std::cout << "Posted " << count << " scheduled payment(s).\n";
    if (count == batch_limit) std::cout << "Batch limit reached; use 'due' to check for more.\n";
}

// O(A + input/output bytes) for the form; one book edit plus the selected
// operation's posting cost. A due schedule can generate up to batch_limit postings.
void payment(BookDatabase& db, bool recurring) {
    const auto& book = db.book();
    accounts(book);
    if (book.accounts().empty()) return;
    const auto kind = choice<EntryKind>(ask("Payment (income / expense / transfer / subscription / debt / invest)"), entry_names);
    if (kind == EntryKind::opening || kind == EntryKind::redeem)
        throw std::invalid_argument("Use 'new' for opening balances or 'redeem' for investments");
    const bool paired = kind == EntryKind::transfer || kind == EntryKind::principal;
    if (kind == EntryKind::principal)
        std::cout << "Borrow: payable to cash. Repay: cash to payable. Lend: cash to receivable. Collect: receivable to cash.\n";
    const auto source = ask_account(book, paired ? "From account ID" : "Cash account ID");
    const auto currency = book.account(source).balance.currency();
    ScheduleTerms terms;
    if (paired) terms.destination = ask_account(book, "To account ID");
    const auto amount = ask_money("Amount", currency);
    if (kind == EntryKind::transfer) {
        const auto target = book.account(terms.destination).balance.currency();
        terms.received = currency == target ? amount : ask_money("Amount received", target);
    }
    if (kind == EntryKind::invest)
        terms.annual_basis_points = number<std::uint32_t>(ask("Annual rate in basis points (525 = 5.25%)", "0"), "Invalid rate");
    const auto name = ask("Description");
    const auto date = ask_date(recurring ? "First due date" : "Posting date");
    const Payment input{kind, source, amount, date, name, terms};
    if (recurring) {
        const auto frequency = choice<Frequency>(ask("Repeat (weekly / monthly / daily / yearly)", "monthly"), frequencies);
        const auto [id, count] = input.schedule(db, frequency, today());
        std::cout << "Created schedule #" << id.value << ". ";
        posted(count);
        return;
    }
    input.record(db);
    std::cout << "Recorded " << name << ".\n";
}

// O(S + output bytes). Read saved cursors; listing never posts a payment.
void schedules(const Book& book) {
    if (book.schedules().empty()) std::cout << "No schedules.\n";
    std::size_t id = 0;
    for (const auto& s : book.schedules()) {
        std::cout << '#' << ++id << "  " << s.description << " | " << entry_names[int(s.kind)] << " | "
                  << money_text(s.amount) << " | " << book.account(s.account).name;
        if (s.terms.destination.value) std::cout << " -> " << book.account(s.terms.destination).name;
        if (s.terms.received && s.terms.received->currency() != s.amount.currency())
            std::cout << " (" << money_text(*s.terms.received) << ')';
        std::cout << " | " << frequencies[int(s.frequency)] << " | "
                  << (s.next ? "next " + date_text(*s.next) : "stopped") << '\n';
    }
}

// O(J + output bytes); preserve posting order even for backdated entries.
void journal(const Book& book) {
    if (book.journal().empty()) std::cout << "No postings.\n";
    std::size_t id = 0;
    for (const auto& e : book.journal()) {
        const auto& a = book.account(e.account);
        std::cout << '#' << ++id << "  " << date_text(e.date) << " | " << entry_names[int(e.kind)]
                  << " | " << a.name << ' ' << money_text(Money{e.change, a.balance.currency()});
        if (e.other.value) {
            const auto& to = book.account(e.other);
            std::cout << " -> " << to.name << ' ' << money_text(Money{e.other_change, to.balance.currency()});
        }
        if (!e.description.empty()) std::cout << " | " << e.description;
        if (e.investment.value) std::cout << " | " << book.investment(e.investment).name;
        std::cout << '\n';
    }
}

// O(s + displayed bytes) for s receipt nodes; editing adds one local split
// and a durable database edit. An explicit stack also handles deep receipts.
void receipt(BookDatabase& db) {
    const LedgerEntryId payment{number<std::uint64_t>(ask("Posting ID (from journal)"), "Invalid posting ID")};
    const auto& posting = db.book().entry(payment);
    if (!creates_receipt(posting.kind)) throw std::invalid_argument("This posting has no receipt");
    const auto currency = db.book().account(posting.account).balance.currency();
    const auto& tree = db.book().expenses(currency);
    std::vector<std::pair<NodeId, std::size_t>> pending{{posting.purchase, 0}};
    while (!pending.empty()) {
        const auto [id, depth] = pending.back();
        pending.pop_back();
        const auto& node = tree.node(id);
        std::cout << std::string(depth * 2, ' ') << '#' << id.value << "  " << node.name << " | "
                  << money_text(Money{node.amount_minor_units, currency}) << '\n';
        for (auto child = node.children.rbegin(); child != node.children.rend(); ++child)
            pending.emplace_back(*child, depth + 1);
    }
    const auto selected = ask("Item ID to split (blank to return)");
    if (selected.empty()) return;
    const NodeId id{number<std::uint64_t>(selected, "Invalid receipt item ID")};
    const auto& node = tree.node(id);
    if (node.transaction_id != posting.purchase || !node.children.empty())
        throw std::invalid_argument("Select an unsplit item on this receipt");
    std::vector<ExpenseSplit> parts;
    for (;;) {
        const auto name = ask("Component name (blank to finish)");
        if (name.empty()) break;
        parts.push_back({name, ask_money("Component amount", currency), {}, {}});
    }
    db.edit("Split receipt", [&](Book& b) { b.split_receipt(payment, id, std::move(parts)); });
    std::cout << "Receipt split. Account balance unchanged.\n";
}

// O(I + output bytes) for I independently redeemable investment lots.
void holdings(const Book& book) {
    if (book.investments().empty()) std::cout << "No investments.\n";
    std::size_t id = 0;
    for (const auto& i : book.investments())
        std::cout << '#' << ++id << "  " << i.name << " | " << money_text(i.principal) << " | "
                  << i.annual_basis_points << " bp | funded " << date_text(i.start) << " | "
                  << (i.redeemed ? "redeemed " + date_text(*i.redeemed) : "open") << '\n';
}

constexpr std::string_view menu =
    "Accounts: accounts, new\nPayments: record, journal, receipt, investments, redeem\n"
    "Schedules: schedule, schedules, due, cancel\nBook: undo, redo, refresh, help, quit\n";

// O(command bytes) dispatch plus the selected operation. A failed form
// never submits a partial edit; EOF exits cleanly even in the middle of a form.
void session(BookDatabase& db) {
    try { posted(post_due(db, today())); }
    catch (const std::exception& e) { std::cout << "Due payments not applied: " << e.what() << "\n"; }
    std::cout << menu << "Type :back to leave a form.\n";
    for (;;) {
        try {
            const auto action = ask("Moneta");
            if (action == "quit" || action == "exit") return;
            if (action == "accounts") accounts(db.book());
            else if (action == "new") new_account(db);
            else if (action == "record" || action == "schedule") payment(db, action == "schedule");
            else if (action == "schedules") schedules(db.book());
            else if (action == "due") {
                const auto id = ask("Schedule ID or all", "all");
                std::optional<ScheduleId> only;
                if (id != "all") only = ScheduleId{number<std::uint64_t>(id, "Invalid schedule ID")};
                posted(post_due(db, ask_date("Post through date (inclusive)"), only));
            } else if (action == "cancel") {
                schedules(db.book());
                const ScheduleId id{number<std::uint64_t>(ask("Stop schedule ID"), "Invalid schedule ID")};
                db.edit("Stop schedule", [&](Book& b) { b.cancel(id); });
                std::cout << "Stopped schedule #" << id.value << ". Past payments are unchanged.\n";
            } else if (action == "journal") journal(db.book());
            else if (action == "receipt") receipt(db);
            else if (action == "investments") holdings(db.book());
            else if (action == "redeem") {
                holdings(db.book());
                const InvestmentId id{number<std::uint64_t>(ask("Investment ID"), "Invalid investment ID")};
                const auto date = ask_date("Redemption date");
                db.edit("Redeem investment", [&](Book& b) { b.redeem(id, date); });
                std::cout << "Redeemed investment #" << id.value << ".\n";
            } else if (action == "undo") std::cout << (db.undo() ? "Undone.\n" : "Nothing to undo.\n");
            else if (action == "redo") std::cout << (db.redo() ? "Redone.\n" : "Nothing to redo.\n");
            else if (action == "refresh") { db.refresh(); std::cout << "Book refreshed.\n"; }
            else if (action == "help") std::cout << menu;
            else if (!action.empty()) std::cout << "Unknown command. Type help for the menu.\n";
        } catch (const Back&) {
            std::cout << "Cancelled.\n";
        } catch (const EndOfInput&) {
            return;
        } catch (const std::out_of_range&) {
            std::cout << "Not applied: unknown record ID.\n";
        } catch (const std::exception& e) {
            std::cout << "Not applied: " << e.what() << '\n';
        }
    }
}
} // namespace

// Startup materializes one SQLite book; subsequent costs depend on user actions.
int main(int argc, char** argv) {
    if (argc > 2 || (argc == 2 && std::string_view{argv[1]} == "--help")) {
        std::cout << "Usage: moneta [book.sqlite]\nOpen a local accounting book (default: moneta.sqlite).\n";
        return argc > 2 ? 1 : 0;
    }
    try {
        const auto path = argc == 2 ? argv[1] : "moneta.sqlite";
        moneta::BookDatabase db{path};
        std::cout << "Moneta | " << path << '\n';
        session(db);
    } catch (const std::exception& e) {
        std::cerr << "Cannot open book: " << e.what() << '\n';
        return 1;
    }
}
