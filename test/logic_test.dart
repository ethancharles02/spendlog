import 'package:spendlog/budget_page.dart';
import 'package:spendlog/logic.dart';
import 'package:spendlog/spending_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  csvTests();
  test('parseNotification', () {
    expect(parseNotification('Starbucks', r'$4.50 with Visa •••• 1234'), (cents: 450, vendor: 'Starbucks'));
    expect(parseNotification('Best Buy', r'$1,234.56 with Mastercard'), (cents: 123456, vendor: 'Best Buy'));
    expect(parseNotification(r'$12 at Shell', null), (cents: 1200, vendor: 'Shell'));
    expect(parseNotification(r'Paid $3.00', 'with Visa'), (cents: 300, vendor: 'Unknown'));
    expect(parseNotification('Find My Device', 'Your phone is locatable'), null);
    expect(parseNotification('Amazon', r'-$12.50 to Visa •••• 1234'), (cents: -1250, vendor: 'Amazon'));
    expect(parseNotification('Amazon', r'−$3.00'), (cents: -300, vendor: 'Amazon'));
    expect(parseNotification('Amazon', r'$-3.00'), (cents: -300, vendor: 'Amazon'));
    expect(parseNotification('Gas - Shell', r'$40.00'), (cents: 4000, vendor: 'Gas - Shell'));
    const discover =
        'As You Requested \nA transaction of \$4.50 has been initiated at COFFEE SHOP #12 on January 5, 2026. Tap to view.  ';
    expect(parseNotification('Purchase Alert', discover), (cents: 450, vendor: 'COFFEE SHOP #12'));
  });

  test('parseAlert', () {
    const discover =
        'As You Requested \nA transaction of \$4.50 has been initiated at COFFEE SHOP #12 on January 5, 2026. Tap to view.';
    const pattern = 'A transaction of {amount} has been initiated at {vendor} on';
    expect(parseAlert('Purchase Alert', discover, [pattern]), (cents: 450, vendor: 'COFFEE SHOP #12'));
    expect(parseAlert('Purchase Alert', r'Your payment of $50.00 was received.', [pattern]), null);
    // A second pattern, and a pattern without {vendor}: the title is the vendor.
    expect(parseAlert('Starbucks', r'$4.50 with Visa', [pattern, '{amount} with']), (cents: 450, vendor: 'Starbucks'));
    expect(parseAlert('Bank', r'Spent $1,234.56 at Best Buy', [r'spent $ {amount} at {vendor}']), (
      cents: 123456,
      vendor: 'Best Buy',
    ));
    expect(parseAlert('Bank', r'Refund of -$3.00 from Shop (A.B)', ['refund of {amount} from {vendor}']), (
      cents: -300,
      vendor: 'Shop (A.B)',
    ));
    // The text after {vendor} must end at a word end, so a dot or a short word inside the vendor does not cut it.
    expect(parseAlert('Bank', r'Spent $5.00 at Amazon.com. Tap', ['spent {amount} at {vendor}.']), (
      cents: 500,
      vendor: 'Amazon.com',
    ));
    expect(parseAlert('Starbucks', r'$4.50 with Visa', []), (cents: 450, vendor: 'Starbucks'));
  });

  test('vendorKey', () {
    expect(vendorKey('STARBUCKS #1234'), 'starbucks');
    expect(vendorKey("JOE'S DINER #2"), 'joes diner');
  });

  test('suggestCategory', () {
    final vendors = [
      (key: 'amzn mktp us k', displayName: 'Amazon', categoryId: 3),
      (key: 'joes diner', displayName: null, categoryId: 2),
      (key: 'no category yet', displayName: 'Nothing', categoryId: null),
    ];
    expect(suggestCategory('AMZN Mktp US*2K3', '', vendors), 3); // same vendor
    expect(suggestCategory('', 'amazon', vendors), 3); // same name, any case
    expect(suggestCategory("JOE'S DINER #7", 'Joes', vendors), 2);
    expect(suggestCategory('Amazon.com', 'Amazon.com', vendors), null); // no partial matches
    expect(suggestCategory('KROGER #512', 'Kroger', vendors), null); // no built-in store list
    expect(suggestCategory('', 'Nothing', vendors), null);
  });

  test('nameOptions', () {
    const names = ['Amazon', 'Kroger', 'Kro', 'Joes Diner'];
    expect(nameOptions('KROGER #512', names), ['Kroger']); // whole name inside, not "Kro"
    expect(nameOptions('ama', names), ['Amazon']);
    expect(nameOptions('', names), names);
    expect(nameOptions('kroger', names), []); // already exact
    expect(nameOptions("JOE'S DINER #2", names), ['Joes Diner']);
  });

  test('sortCategories', () {
    // name: (spent, budget)
    const data = {'gifts': (500, null), 'Auto': (900, 1000), 'Dining': (300, 100), 'Pets': (700, null)};
    List<String> sorted(BudgetSort sort, bool descending) =>
        ([for (final (i, n) in data.keys.indexed) (id: i, name: n, budgetCents: null)]..sort(
              sortCategories(
                sort,
                descending: descending,
                spent: (c) => data[c.name]!.$1,
                budget: (c) => data[c.name]!.$2,
              ),
            ))
            .map((c) => c.name)
            .toList();
    expect(sorted(BudgetSort.spent, true), ['Auto', 'Pets', 'gifts', 'Dining']);
    expect(sorted(BudgetSort.name, false), ['Auto', 'Dining', 'gifts', 'Pets']);
    expect(sorted(BudgetSort.over, true), ['Dining', 'Auto', 'Pets', 'gifts']);
    expect(sorted(BudgetSort.over, false), ['Auto', 'Dining', 'gifts', 'Pets']); // no budget stays last
  });

  test('spendingRows', () {
    final categories = [for (var i = 1; i <= 10; i++) (id: i, name: 'C$i', budgetCents: null)];
    final few = spendingRows({1: 100, 2: 300, null: 200, 3: -50, 4: 0}, categories);
    expect(few.rows.map((r) => r.name), ['C2', 'Uncategorized', 'C1', 'C3']);
    expect((few.own, few.sliced), (3, 3)); // a refund has no slice
    expect(spendingRows({for (var i = 1; i <= 8; i++) i: i}, categories).own, 8);
    final many = spendingRows({for (var i = 1; i <= 10; i++) i: i}, categories);
    expect((many.own, many.sliced), (7, 10)); // the other 3 share a slice
  });

  test('typedCents', () {
    expect(typedCents(r'$1,250.50 '), 125050);
    expect(typedCents('0'), 0);
    for (final wrong in ['', '1.2.3', '-5', 'abc', 'NaN']) {
      expect(typedCents(wrong), isNull);
    }
  });

  test('dollars', () {
    expect(dollars(450), r'$4.50');
    expect(dollars(123456789), r'$1,234,567.89');
    expect(dollars(-5), r'-$0.05');
    expect(signedDollars(450), r'+$4.50');
    expect(signedDollars(-450), r'-$4.50');
    expect(signedDollars(0), r'$0.00');
  });
}

void csvTests() {
  test('toCsv', () {
    final rows = [
      ['Date', 'Name', 'Note'],
      ['2026-12-01', 'Joe\'s, "Diner"', 'line 1\nline 2'],
      ['2026-12-02', 'Shell', ''],
    ];
    expect(toCsv(rows).split('\r\n').first, 'Date,Name,Note');
    expect(parseCsv(toCsv(rows)), rows);
    expect(
      toCsv([
        ['=1+1', '@x', '-5.00'],
      ]),
      "'=1+1,'@x,-5.00",
    ); // formulas stay text, negative amounts stay numbers
  });

  test('periodIncome', () {
    final incomes = <Income>[
      (id: 1, month: null, cents: 4000, note: 'Salary'),
      (id: 2, month: 202612, cents: 500, note: 'Bonus'),
      (id: 3, month: 202611, cents: 100, note: 'Gift'),
    ];
    expect(periodIncome(incomes, [202612]), 4500);
    expect(periodIncome(incomes, [202611, 202612]), 8600);
    expect(periodIncome([], [202612]), 0);
  });

  test('monthRange', () {
    expect(monthRange(202611, 202702), [202611, 202612, 202701, 202702]);
    expect(monthRange(202612, 202612), [202612]);
  });

  test('parseCsv and headerIndex', () {
    const csv =
        '\uFEFFDescription,,Summary Amt.\r\nBeginning balance,,"1,000.00"\r\n\r\n'
        'Date,Description,Amount,Running Bal.\r\n'
        '12/01/2026,"JOE\'S ""BEST"" DINER, NYC",-12.50,987.50\r\n'
        '12/02/2026,PAYMENT THANK YOU,500.00,1487.50\n';
    final rows = parseCsv(csv);
    expect(rows.length, 5);
    expect(rows[3][1], 'JOE\'S "BEST" DINER, NYC');
    expect(headerIndex(rows), 2);
    expect(guessColumns(rows[2]), (date: 0, description: 1, amount: 2));
    expect(guessChargesNegative(rows.sublist(3), 2), false); // tie: one charge, one payment
  });

  test('headerIndex ignores an empty field at the end of data rows', () {
    final rows = parseCsv('Date,Description,Amount\n12/01/2026,A,-1.00,\n12/02/2026,B,-2.00,\n12/03/2026,C,-3.00,\n');
    expect(headerIndex(rows), 0);
  });

  test('guessColumns prefers the description column', () {
    final chaseChecking = ['Details', 'Posting Date', 'Description', 'Amount', 'Type', 'Balance', 'Check or Slip #'];
    expect(guessColumns(chaseChecking), (date: 1, description: 2, amount: 3));
  });

  test('guessColumns prefers transaction date', () {
    expect(guessColumns(['Post Date', 'Transaction Date', 'Merchant', 'Debit', 'Credit']), (
      date: 1,
      description: 2,
      amount: 3,
    ));
  });

  test('parseDate and parseAmount', () {
    expect(parseDate('12/5/26'), DateTime(2026, 12, 5));
    expect(parseDate('2026-12-05'), DateTime(2026, 12, 5));
    expect(parseDate('Pending'), null);
    expect(parseDate('13/01/2026'), null); // day/month order, not a valid month
    expect(parseAmount('−4.20'), -420); // Unicode minus
    expect(parseAmount(r'-$1,234.56'), -123456);
    expect(parseAmount('(12.50)'), -1250);
    expect(parseAmount('7'), 700);
    expect(parseAmount(''), null);
  });

  test('bankLines signs charges positive and skips bad rows', () {
    final rows = [
      ['12/01/2026', 'STARBUCKS', '-6.45'],
      ['12/02/2026', 'PAYMENT', '500.00'],
      ['bad date', 'X', '-1.00'],
      ['12/03/2026', 'SHORT ROW'],
    ];
    const m = (date: 0, description: 1, amount: 2, chargesNegative: true);
    expect(bankLines(rows, m), [
      (date: DateTime(2026, 12, 1), description: 'STARBUCKS', cents: 645),
      (date: DateTime(2026, 12, 2), description: 'PAYMENT', cents: -50000),
    ]);
  });

  test('matchBank', () {
    final bank = [
      (date: DateTime(2026, 12, 3), description: 'STARBUCKS', cents: 645), // posted 2 days later
      (date: DateTime(2026, 12, 3), description: 'STARBUCKS', cents: 645), // second identical charge
      (date: DateTime(2026, 12, 10), description: 'KROGER', cents: 8412), // too far from purchase
      (date: DateTime(2026, 12, 4), description: 'UNKNOWN LLC', cents: 9999),
      (date: DateTime(2026, 12, 5), description: 'REFUND', cents: -645), // matches the logged refund, not the charge
    ];
    final purchases = [
      (time: DateTime(2026, 12, 1, 23, 30), cents: 645),
      (time: DateTime(2026, 12, 2), cents: 8412),
      (time: DateTime(2026, 12, 6), cents: -645),
    ];
    final r = matchBank(bank, purchases);
    expect(r.unmatched.map((b) => b.description), ['STARBUCKS', 'UNKNOWN LLC', 'KROGER']);
    expect(r.matched.map((m) => m.$2), [0, 2]);
    // A rejected pair is skipped, so the line stays unmatched.
    final again = matchBank(bank, purchases, skip: (b, i) => b.description == 'REFUND' && i == 2);
    expect(again.unmatched.map((b) => b.description), contains('REFUND'));
  });

  test('importRows reads an export and skips rows without a date or amount', () {
    final rows = parseCsv(
      'Date,Name,Vendor,Category,Amount,Note,Resolved\n'
      '2026-03-05,Game Shop,PAYPAL *GAME SHOP,Fun,12.34,"a gift, wrapped",true\n'
      '2026-03-06,Refund,,,-5.00,,no\n'
      'total,,,,7.34,,\n',
    );
    final cols = guessImportColumns(rows.first);
    expect(cols, {'date': 0, 'name': 1, 'vendor': 2, 'category': 3, 'amount': 4, 'note': 5, 'resolved': 6});
    final r = importRows(rows.sublist(1), cols);
    expect(r.length, 2);
    expect(
      (r[0].time, r[0].cents, r[0].vendor, r[0].note, r[0].resolved),
      (DateTime(2026, 3, 5, 12), 1234, 'PAYPAL *GAME SHOP', 'a gift, wrapped', true),
    );
    expect(
      (r[1].cents, r[1].vendor, r[1].category, r[1].resolved, r[1].source),
      (-500, 'Refund', null, false, 'manual'),
    );
  });

  test('alreadyLogged matches each logged purchase to one row', () {
    ImportRow row(int cents) => (
      time: DateTime(2026, 8, 5, 12),
      cents: cents,
      name: 'Burger Stand',
      vendor: 'Burger Stand',
      category: null,
      note: null,
      resolved: false,
      source: 'manual',
    );
    final log = [(time: DateTime(2026, 8, 5, 9), cents: 200, vendor: 'BURGER STAND', name: null)];
    expect(alreadyLogged([row(200), row(200), row(180)], log), {0});
  });

  test('importTable finds the header row, or none', () {
    // The last column is mostly empty, which used to make the first purchase the header.
    final noted = importTable(parseCsv('Date,Amount,Note\n2026-01-02,1.00,\n2026-01-03,2.00,\n2026-01-04,3.00,hi\n'));
    expect(noted.header, ['Date', 'Amount', 'Note']);
    expect(noted.data.length, 3);
    final bare = importTable(parseCsv('2026-01-02,Cafe,1.00\n2026-01-03,Cafe,2.00\n'));
    expect(bare.header, ['', '', '']);
    expect(bare.data.length, 2);
  });

  test('alreadyLogged also matches the display name of a logged purchase', () {
    final row = importRows(parseCsv('Date,Name,Amount\n2026-01-02,Corner Cafe,4.50\n'), {
      'date': 0,
      'name': 1,
      'amount': 2,
    });
    final log = [
      (time: DateTime(2026, 1, 2, 8), cents: 450, vendor: 'CORNER CAFE #12 SPRINGFIELD', name: 'Corner Cafe'),
    ];
    expect(alreadyLogged(row, log), {0});
  });

  test('an export imports again without duplicates or added quotes', () {
    final file = toCsv([
      ['Date', 'Vendor', 'Amount', 'Note'],
      ['2026-01-02', '76', '40.00', '@home'],
    ]);
    final t = importTable(parseCsv(file));
    final row = importRows(t.data, guessImportColumns(t.header));
    expect(row.single.note, '@home');
    final log = [(time: DateTime(2026, 1, 2, 8), cents: 4000, vendor: '76', name: null)];
    expect(alreadyLogged(row, log), {0});
    expect(alreadyLogged(row, [(time: DateTime(2026, 1, 2), cents: 4000, vendor: '7-11', name: null)]), isEmpty);
  });

  test('importTable never uses a purchase as the header', () {
    final t = importTable(parseCsv('Posted,Payee,Charge,Memo\n2026-01-02,Cafe,1.00\n2026-01-03,Cafe,2.00\n'));
    expect(t.header, ['Posted', 'Payee', 'Charge', 'Memo']);
    expect(t.data.length, 2);
  });
}
