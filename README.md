# Finance Viewer

Finance Viewer is an Android app that keeps a log of your purchases. It reads the purchase alerts of the Discover app and adds each purchase to the log. You can also add a purchase by hand.

The app has four tabs:

- **Purchases**: The purchases of one month, with a category for each purchase. A refund is a purchase with a negative amount. The app suggests the category that you used last time for the same name. You can sort the list by date, by resolved status, or by amount, in ascending or descending order. Touch and hold a purchase to select more purchases. Drag your finger up or down without lifting it to select the purchases between. Near the top or bottom edge of the list, the list scrolls. Then you can select all purchases of the list, or delete the selected purchases.
- **Budget**: The spending for each category in one month or in one whole year, against the budget for each category. Tap a category to give it an own budget for one month. Clear the value to use the default again. For a whole year, the budget is the sum of the monthly budgets. In the current year, the app counts only the months up to this month. The **Income** row shows the net change of the period after the spending. In the monthly view, tap **Income** to add a one-time income for that month. Tap **Uncategorized** to see the purchases of that period that do not have a category.
- **Bank check**: Compares a bank CSV file with the log. Each bank line that matches a purchase shows next to that purchase. All new matches start selected. Tap a match, or touch and hold and drag, to change the selection. **Confirm resolved** marks the purchases of the selected matches as resolved. **Not a match** splits the selected matches. A match with a purchase that is already resolved goes directly to **Confirmed matches**. The page also lists the charges and credits that are not in the log. The app remembers the CSV columns for each bank.
- **Profile**: Settings. **Manage categories** adds, renames, and deletes categories. When you delete a category that has purchases, you move all of them to one category, or you pick a category for each purchase. **Budgets and income** sets your default monthly incomes, each with a note, and the default budget for each category. The top of this page shows the net change per month and per year: the income minus the budgets. A month uses the default when it does not have its own budget. A change to a default budget also removes the own budgets of this month and later months.

A net change is green for a gain and red for a loss.

A resolved purchase is a purchase that a bank check confirmed, or that you marked as resolved.

A new purchase is a purchase that the app added from a notification and that you did not open yet. The list shows a dot and a bold name for each new purchase. The app also shows a notification with the number of new purchases. This number decreases when you open a new purchase.

## Data

All data stays on the phone in the SQLite database `finance.db`. The Kotlin service `CardListener` writes each captured notification to the `raw_notifications` table. The Flutter code owns all other tables.

## Run the app

1. Connect an Android phone with USB debugging on.
2. Run `flutter run`.
3. In the app, tap **Grant**.
4. Turn on notification access for Finance Viewer.
5. If Android blocks notification access, open **App info** > ⋮ > **Allow restricted settings**.

If your default JDK is newer than JDK 21, Gradle does not start. Set Flutter to use JDK 21:

```sh
flutter config --jdk-dir=/usr/lib/jvm/java-21-openjdk
```

## Test

Run the unit tests for the notification parser, the vendor matching, and the CSV import:

```sh
flutter test
```

Debug builds also capture notifications from `adb`. To add a test purchase without a payment, send a notification:

```sh
adb shell "cmd notification post -t 'Starbucks' test '\$6.45 with Visa •••• 1234'"
```
