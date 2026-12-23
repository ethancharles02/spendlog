# Spendlog

Spendlog is an Android app that keeps a household log of card purchases. It reads the purchase alerts of your card and bank apps, so most purchases go into the log without typing. With a complete log, you can see where the money goes and find charges on your bank statement that nobody in the household made.

## What sets it apart

- **Purchases from alerts:** Spendlog reads the notifications of the card and bank apps that you choose. A short pattern for each app, such as `Spent {amount} at {vendor}`, shows where the amount and the vendor are. Spendlog needs no bank login and no bank connection service.
- **No account needed:** Without sign-in, all data stays on the phone. Sign in with Google later, and the data moves to your account. An account that already has data gets the purchases and vendor names.
- **Shared by the household:** Each person who signs in with Google can share their profile with other people. Each phone adds its card purchases to the selected profile.
- **Bank statement check:** Spendlog compares the CSV file of your bank with the log. It shows the charges that nobody logged, so you can find fraud fast.
- **Budgets:** Each category has a monthly budget. Spendlog shows the spending against the budget and the income, for each month and for the year.
- **Offline use:** All changes work offline. When signed in, they sync when the phone is online again. New card purchases go to the cloud in the background, also when the app is closed.
- **Privacy:** The text of the alerts stays on the phone. Only the amount, the vendor, and the time of each purchase go to the cloud. Spendlog has no ads and no analytics. See the [privacy policy](docs/privacy.html).

## Build

The Firebase configuration files are not in git. To make them for a new clone:

1. In the Firebase console, create a project with the **Google** sign-in provider and a Firestore database.
2. Run `flutterfire configure --platforms=android`.
3. Add the SHA-1 fingerprint of your signing key to the Android app.
4. Deploy the security rules with `firebase deploy --only firestore:rules`.

Then run `flutter run` with an Android phone connected, and `flutter test` for the unit tests. Gradle needs JDK 21 or older (`flutter config --jdk-dir=...`).

GitHub Pages publishes the privacy policy and the data deletion page from the `docs` folder of the `master` branch.
