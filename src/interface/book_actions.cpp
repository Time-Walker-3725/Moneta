#include "book_actions.hpp"

#include <algorithm>
#include <ctime>
#include <iomanip>
#include <sstream>

namespace moneta::ui {
using namespace std::chrono;

// O(1): local civil date, with no UTC-midnight shift for the user's book.
Date today() {
    const auto now = std::time(nullptr);
    const auto* local = std::localtime(&now);
    if (!local) throw std::runtime_error("Cannot read the local calendar date");
    return year{local->tm_year + 1900}/(local->tm_mon + 1)/local->tm_mday;
}

// O(1): supported calendar years and minor-unit amounts have bounded width.
std::string date_text(Date date) {
    std::ostringstream out;
    const int y = int(date.year());
    if (y < 0) out << '-';
    out << std::setfill('0') << std::setw(4) << (y < 0 ? -y : y)
        << '-' << std::setw(2) << unsigned(date.month()) << '-' << std::setw(2) << unsigned(date.day());
    return out.str();
}

// O(B). Check ranges before narrowing to calendar types.
Date parse_date(std::string_view s) {
    constexpr auto error = "Enter a valid calendar date as YYYY-MM-DD";
    if (s.size() < 10 || s[s.size()-6] != '-' || s[s.size()-3] != '-') throw std::invalid_argument(error);
    const int y = number<int>(s.substr(0, s.size()-6), error);
    if (y < int(year::min()) || y > int(year::max())) throw std::invalid_argument(error);
    const Date result = year{y}/month{number<unsigned>(s.substr(s.size()-5, 2), error)}
        /day{number<unsigned>(s.substr(s.size()-2), error)};
    if (!result.ok()) throw std::invalid_argument(error);
    return result;
}

// O(B). Scale decimal digits directly, including negative opening balances;
// no floating point or rounding. from_chars checks the final signed 64-bit range.
Money parse_money(std::string_view digits, Currency currency) {
    const bool negative = digits.starts_with('-');
    if (negative) digits.remove_prefix(1);
    const auto dot = digits.find('.');
    const auto whole = digits.substr(0, dot);
    const auto fraction = dot == digits.npos ? std::string_view{} : digits.substr(dot + 1);
    const auto scale = currency.decimal_places();
    if ((whole.empty() && fraction.empty()) || fraction.size() > scale ||
        whole.find_first_not_of("0123456789") != whole.npos || fraction.find_first_not_of("0123456789") != fraction.npos)
        throw std::invalid_argument("Enter a decimal amount within the currency's precision");
    std::string minor = negative ? "-" : "";
    minor.append(whole).append(fraction).append(scale - fraction.size(), '0');
    return Money{number<std::int64_t>(minor, "Amount exceeds the supported range"), currency};
}

// O(1) bounded digits; format INT64_MIN without negating it.
std::string money_text(Money amount) {
    auto digits = std::to_string(amount.minor_units());
    const std::size_t sign = digits.front() == '-' ? 1 : 0;
    const auto scale = amount.currency().decimal_places();
    if (scale) {
        if (digits.size() - sign <= scale) digits.insert(sign, scale + 1 - (digits.size() - sign), '0');
        digits.insert(digits.size() - scale, 1, '.');
    }
    return digits + " " + std::string{amount.currency().code()};
}

void Payment::record(BookDatabase& db) const {
    db.edit("Record " + description, [&](Book& b) {
        switch (kind) {
        case EntryKind::income: b.income(source, amount, date, description); break;
        case EntryKind::expense: b.spend(source, amount, date, description); break;
        case EntryKind::subscription: b.subscription(source, amount, date, description); break;
        case EntryKind::transfer: b.transfer(source, terms.destination, amount, terms.received.value_or(amount), date, description); break;
        case EntryKind::principal: b.principal(source, terms.destination, amount, date, description); break;
        case EntryKind::invest: b.invest(source, amount, terms.annual_basis_points, date, description); break;
        default: throw std::logic_error("Unsupported payment");
        }
    });
}

std::pair<ScheduleId, std::size_t> Payment::schedule(BookDatabase& db, Frequency frequency, Date through) const {
    ScheduleId id;
    std::size_t count = 0;
    db.edit("Schedule " + description, [&](Book& b) {
        id = b.add_schedule(kind, source, amount, description, date, frequency, {}, terms);
        count = b.run_due(id, through, batch_limit);
    });
    return {id, count};
}

// O(S) when nothing is due, without copying the book or opening a write
// transaction. Otherwise pay one durable edit plus the bounded scheduler work.
std::size_t post_due(BookDatabase& db, Date cutoff, std::optional<ScheduleId> only) {
    const auto& book = db.book();
    const auto due = [&](const Schedule& s) { return s.next && *s.next <= cutoff; };
    const bool pending = only ? due(book.schedule(*only))
        : std::any_of(book.schedules().begin(), book.schedules().end(), due);
    std::size_t count = 0;
    if (pending) db.edit("Post due payments", [&](Book& b) {
        count = only ? b.run_due(*only, cutoff, batch_limit) : b.run_due(cutoff, batch_limit);
    });
    return count;
}

} // namespace moneta::ui
