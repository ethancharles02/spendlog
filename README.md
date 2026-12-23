# Spendlog

Spendlog is an Android app that keeps a log of your purchases. It reads the purchase alerts of apps that you choose, for example the Discover app, and adds each purchase to the log. You can also add a purchase by hand.

You sign in with Google. Each Google account has one profile. You can share your profile with other people, and you can open the profiles that other people share with you.

The app has three tabs, and a Profile menu:

- **Purchases**: The purchases of one month, with a category for each purchase. A refund is a purchase with a negative amount. When the category of a purchase has a budget, a small bar under the amount shows how much of the budget the category used this month. If the category is over its budget, the amount and the bar are red. The app suggests the category that you used last time for the same name. You can sort the list by date, by resolved status, or by amount, in ascending or descending order. Touch and hold a purchase to select more purchases. Drag your finger up or down without lifting it to select the purchases between. Near the top or bottom edge of the list, the list scrolls. Then you can select all purchases of the list, or delete the selected purchases.
- **Budget**: The spending for each category in one month or in one whole year, against the budget for each category. Tap a category to see its purchases. Tap the pencil of a category to give it an own budget for one month. Clear the value to use the default again. For a whole year, the budget is the sum of the monthly budgets. In the current year, the app counts only the months up to this month. The **Income** row shows the net change of the period after the spending. In the monthly view, tap **Income** to add a one-time income for that month. Tap **Uncategorized** to see the purchases of that period that do not have a category.
- **Bank check**: Compares a bank CSV file with the log. Each bank line that matches a purchase shows next to that purchase. All new matches start selected. Tap a match, or touch and hold and drag, to change the selection. **Confirm resolved** marks the purchases of the selected matches as resolved. **Not a match** splits the selected matches. A match with a purchase that is already resolved goes directly to **Confirmed matches**. The page also lists the charges and credits that are not in the log. The app remembers the CSV columns for each bank.
- **Profile**: Tap your Google picture at the top right of a tab to open this side menu. It has the profiles, sharing, and settings. Each setting opens from the right, over this menu. Tap the selected profile to pull up the list of profiles, then tap a profile to open it. Your profile shows your Google picture. The profiles of other people show the first letter of the name. The app remembers the selected profile and opens it again at the next start. **Invite people** sends invites to one or more Google emails. Each email that you add shows as a card, and you can remove a card before you send. While you type, the app suggests the contacts of the phone that have an email. The contacts stay on the phone. The other person sees the invite in their Profile menu, with your name and your email, and can accept or decline it. The security rules check that the email is the email of the sender, so an invite cannot pretend to come from someone else. A person who accepts can see and edit your profile. You can stop sharing with a person at any time. **Manage categories** adds, renames, and deletes categories. You can delete a category only when the phone is online, because the app must find all of its purchases. When you delete a category that has purchases, you move all of them to one category, or you pick a category for each purchase. **Budgets and income** sets your default monthly incomes, each with a note, and the default budget for each category. The top of this page shows the net change per month and per year: the income minus the budgets. A month uses the default when it does not have its own budget. A change to a default budget also removes the own budgets of this month and later months. **Export to CSV** saves the purchases of a date range as a CSV file, with the date, name, vendor, category, amount, note, and resolved state. The date range starts as this year up to today. **Notification listening** sets the apps whose notifications become purchases. This setting stays on the phone. A switch turns off one app, or all apps, and keeps their patterns. Each app has one or more patterns: the notification text with `{amount}` and `{vendor}` in their place, for example `Spent {amount} at {vendor}`. Without `{vendor}`, the notification title is the vendor. An app without patterns logs the first dollar amount of each notification. The pattern dialog shows how the pattern reads the newest notification of the app. Tap the notification to copy its text into the pattern.

A net change is green for a gain and red for a loss.

A resolved purchase is a purchase that a bank check confirmed, or that you marked as resolved.

A new purchase is a purchase that the app added from a notification and that nobody opened yet. The app adds these purchases to the selected profile. The list shows a dot and a bold name for each new purchase. The app also shows a notification with the number of new purchases. This number decreases when you open a new purchase.

## Data

Each profile is in Cloud Firestore at `profiles/{owner uid}`, with the collections `purchases`, `categories`, `vendors`, `monthBudgets`, and `incomes`. Invites are in `invites`. The file `firestore.rules` controls who can read and write each document. Firestore keeps a copy on the phone, so the app also works offline. Changes that you make offline go to Firestore when the connection is back. If the server does not answer in 3 seconds, the app reads the copy on the phone for one minute. The top of the Profile menu shows the sync status: the number of changes that are not sent yet, or "up to date". **Sync now** connects again at once, sends the waiting changes, and reads from the server again. While it works, the status shows "syncing". If the changes cannot be sent, a message tells you why. **Sign out** deletes the copy on the phone, so the next account does not see your data. If changes are not sent yet, the app asks first, because they are lost after sign-out. **Reload data from the cloud** in the Profile menu deletes the copy on the phone and downloads it again. The app does this only when it is online and all changes are sent. While it works, the sync status shows "reloading".

Each tab keeps its data while you use other tabs. When you open a tab again, it shows its last data at once and then loads the new data.

The phone keeps its own data in the SQLite database `finance.db`. The Kotlin service `CardListener` writes each captured notification to the `raw_notifications` table. The table `listen_apps` keeps the apps to listen to and their switches, and `listen_patterns` keeps the patterns that read their alerts. The `meta` value `listening_off` turns off all apps. Then it starts `uploadInBackground()` in `main.dart`, which sends the new purchases to the cloud. Thus the cloud gets the purchase also when the app is closed. The tables `meta` and `csv_mappings` keep the app state and the CSV columns. At the first sign-in of a new profile, the app moves the data from before sign-in into the profile.

## Set up Firebase

The Firebase configuration files are not in git. To make them for a new clone:

1. In the Firebase console, create a project.
2. In **Authentication**, enable the **Google** sign-in provider.
3. In **Firestore Database**, create the database.
4. Run `flutterfire configure --platforms=android`. This command writes `android/app/google-services.json` and `lib/firebase_options.dart`.
5. Add the SHA-1 fingerprint of your signing key to the Android app with `firebase apps:android:sha:create`.
6. Deploy the security rules with `firebase deploy --only firestore:rules`.

## Run the app

1. Connect an Android phone with USB debugging on.
2. Run `flutter run`.
3. Sign in with Google.
4. In the app, tap **Grant**.
5. Turn on notification access for Spendlog.
6. If Android blocks notification access, open **App info** > ⋮ > **Allow restricted settings**.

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
adb shell "cmd notification post -t 'Purchase Alert' test 'A transaction of \$6.45 has been initiated at COFFEE SHOP on January 5, 2026.'"
```
