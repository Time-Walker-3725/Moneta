#pragma once

#include "moneta/storage/book_database.hpp"

#include <charconv>
#include <stdexcept>
#include <utility>

namespace moneta::ui {
// O(B). Reject partial input and out-of-range integers rather than truncating.
template<class T>
T number(std::string_view text, const char* error) {
    T value{};
    const auto [end, status] = std::from_chars(text.data(), text.data() + text.size(), value);
    if (status != std::errc{} || end != text.data() + text.size()) throw std::invalid_argument(error);
    return value;
}

Date today();
std::string date_text(Date date);
Date parse_date(std::string_view text);
Money parse_money(std::string_view text, Currency currency);
std::string money_text(Money amount);

inline constexpr std::size_t batch_limit = 1000;

struct Payment {
    EntryKind kind;
    AccountId source;
    Money amount;
    Date date;
    std::string description;
    ScheduleTerms terms;

    void record(BookDatabase& db) const;
    std::pair<ScheduleId, std::size_t> schedule(BookDatabase& db, Frequency frequency, Date through) const;
};

std::size_t post_due(BookDatabase& db, Date through, std::optional<ScheduleId> only = {});

} // namespace moneta::ui
