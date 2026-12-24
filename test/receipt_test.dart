import 'package:flutter_test/flutter_test.dart';
import 'package:spendlog/receipt.dart';

void main() {
  // A made-up receipt laid out the way ML Kit returns it: labels and amounts are separate lines,
  // and the photo is tilted, so each amount sits a little lower than its label.
  List<ReceiptLine> receipt() {
    ReceiptLine l(String text, int left, int top, int right) => ReceiptLine(text, [left, top, right, top + 20], 3);
    return [
      l('Welcome to Corner Cafe #12', 100, 0, 400),
      l('Springfield, IL 62701', 110, 30, 390),
      l('Jul19\'25 7:42 PM', 120, 60, 380),
      l('SUBTOTAL', 20, 200, 120),
      l('TAX', 20, 230, 70),
      l('TOTAL', 20, 260, 110),
      l('CHANGE DUE', 20, 290, 160),
      l(r'$18.50', 400, 215, 470),
      l(r'$1.48', 400, 245, 470),
      l(r'$19.98', 400, 275, 470),
      l(r'$0.02', 400, 305, 470),
    ];
  }

  test('reads the total, store and date of a receipt', () {
    final r = parseReceipt(receipt());
    expect(r.cents, 1998);
    expect(r.store, 'Corner Cafe');
    expect(r.date, DateTime(2025, 7, 19));
  });

  test('uses a vendor the user already has', () {
    final known = knownVendors([(key: 'corner cafe springfield', displayName: 'Corner Cafe', categoryId: null)]);
    expect(parseReceipt(receipt(), known: known).store, 'corner cafe springfield');
  });

  test('a long reference number is not an amount', () {
    final lines = [
      ...receipt(),
      ReceiptLine('Ref 12345678901234567890.12', [20, 340, 400, 360], 3),
    ];
    expect(parseReceipt(lines).cents, 1998);
  });
}
