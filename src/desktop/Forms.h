#pragma once
#import "Controls.h"
#include "book_actions.hpp"

namespace desktop {
NSString *accountKind(moneta::AccountKind kind);
NSString *entryKind(moneta::EntryKind kind);
NSString *frequencyName(moneta::Frequency frequency);
MNForm *accountForm(moneta::BookDatabase& db);
MNForm *paymentForm(moneta::BookDatabase& db, bool recurring, moneta::EntryKind initialKind,
    void (^onPost)(std::size_t));
MNForm *dueForm(moneta::BookDatabase& db, moneta::ScheduleId selected, void (^onPost)(std::size_t));
MNForm *stopForm(moneta::BookDatabase& db, moneta::ScheduleId id);
MNForm *redeemForm(moneta::BookDatabase& db, moneta::InvestmentId id);
MNForm *splitForm(moneta::BookDatabase& db, moneta::LedgerEntryId payment, moneta::NodeId item);
}
