# Accounting book

A `Book` is a single-writer C++ object. Open one cash account for each wallet or bank account. An account's currency includes its minor-unit scale. A currency code uses one scale throughout a book. IDs start at one, correspond to insertion order, and survive a save and reload. The collection accessors expose read-only records for building an account or schedule picker.

## Posting money

| Action | Effect |
| --- | --- |
| `opening` | Sets the starting amount through the first journal entry affecting the account. A payable opens at zero or below, a receivable at zero or above. |
| `income` | Credits positive income to a cash account. |
| `spend` | Debits cash and creates a linked purchase in that currency's tree. The optional category, tags and location classify the expense. |
| `subscription` | Records one subscription charge with its own journal kind and one splittable receipt. A manual charge does not start a schedule. |
| `transfer` | Debits the source and credits the destination. Same-currency amounts must match. For FX, pass the actual settled amounts. |
| `principal` | Transfers principal between a cash account and a receivable or payable in the same currency. |
| `invest`, `redeem` | Debits invested principal, then credits principal and earned interest once at redemption. |

Cash may be overdrawn. A receivable's positive balance is the amount owed to you. A payable's negative balance is the amount you owe. Borrowing moves principal from payable to cash. Repayment reverses the direction. Lending moves principal from cash to receivable. Collection reverses that direction. Overpaying an obligation throws before either balance changes. Record interest paid as an expense and interest collected as income.

Posting order determines balance validation. Dates determine reporting and interest accrual. The journal retains both transfer legs and their account IDs. `income_total` includes posted income and realized investment interest for the selected account and inclusive dates. Opening balances, transfers and principal movements are excluded.

## FX and fixed-interest investments

`ExchangeRate{usd, jpy, 150, 100}.convert(Money{101, usd})` converts 101 US cents to 152 yen at 150 yen per dollar. The ratio is in target and source **minor units**. Conversion rounds once, half up. Passing the actual received amount directly to `transfer` also supports settlement at a different effective rate.

An investment has a cash account, original amount, funding date, label and nonnegative fixed annual rate in basis points. For example, 525 means 5.25% per year. Simple interest in minor units equals principal × rate × elapsed calendar days ÷ 3,650,000, rounded once, half up. Funding day earns zero interest. Leap days count as elapsed days and the denominator stays 365. `interest` quotes accrued interest. Redemption realizes it and ends accrual. Principal and interest remain separately inspectable.

## Receipts, reports and existing files

Use `entry(payment).purchase` to find a receipt in `expenses(currency)`. Call `split_receipt(payment, node, parts)` to split that purchase or a nested item in place. The components must sum to the original amount. For broader classification changes, copy the tree, apply the existing tree editing API and pass the result to `replace_expenses`. The book validates amount, account, date, location and journal link for each purchase before replacement. Posted amounts are immutable in the journal. The underlying standalone tree retains its original editing API.

`spending_by_location(currency, scope, filter)` groups matching leaves by owning purchase location. The empty optional key groups purchases without a location. A tagged component contributes only its own amount. Different currency trees have independent totals.

To migrate a version-1 standalone tree, load it with `load_tree_file`, register cash accounts and locations corresponding to its numeric IDs, then call `book.import_expenses(tree)` on a fresh hierarchy for that currency. The import preserves receipt IDs, order, splits, tags, merchant text and notes. It posts one debit per purchase and assigns book-local journal IDs. Starting balances should represent balances **before** the imported spending.

## Recurrence and local persistence

Use `add_schedule` for income, expenses, subscriptions, transfers, debt principal or investment funding. The first occurrence is the supplied date, then daily, weekly, monthly or yearly. Weekly means seven calendar days. Monthly and yearly occurrences use the original day or the last valid day of a shorter month: January 31 returns to March 31 after February.

```cpp
book.add_schedule(EntryKind::income, bank, salary, "Salary", payday, Frequency::monthly);
book.add_schedule(EntryKind::transfer, bank, savings_amount, "Weekly savings", payday,
    Frequency::weekly, {}, {.destination = savings});
book.add_schedule(EntryKind::principal, bank, installment, "Loan payment", payday,
    Frequency::monthly, {}, {.destination = loan});
book.add_schedule(EntryKind::invest, bank, contribution, "Fixed deposit", payday,
    Frequency::monthly, {}, {.annual_basis_points = 525});
book.add_schedule(EntryKind::subscription, bank, fee, "Music", payday, Frequency::monthly);
```

The transfer destination is a second cash account. For different currencies, also supply `received` in the destination currency: the fixed amounts are the recorded settlement on **each** occurrence. A debt principal schedule can borrow, lend, repay or collect using the same account directions as manual principal movements. A repayment that exceeds the outstanding principal fails without advancing the cursor. Each scheduled investment funds a **new lot**, accruing from its own funding date; redeem lots individually.

Call `run_due(id, through, limit)` for one schedule or `run_due(through, limit)` for all of them. The cutoff is inclusive and the all-schedules limit is global. Ties on a date post in schedule-ID order. A repeated run resumes at the first unposted date; a fully processed cutoff is a no-op. In a bare book, earlier successes survive a later failure; inside a database edit an exception rolls back the whole batch. `cancel` only stops future occurrences.

Use `BookDatabase::edit` to persist a complete user action immediately. A schedule run wrapped in one edit commits as one revision. `Book::save` creates SQLite files for detached snapshots. `Book::load` recognizes SQLite and text snapshots. See the [SQLite storage guide](sqlite.md).
