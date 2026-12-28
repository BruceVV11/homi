# Test Homi 0.14.0+23 in Android Studio

This internal build enables the new personal tools inside Homi’s five existing tabs. You can test them on this PC without signing in. Use fictional records. The build still has Homi’s existing Firebase configuration. Keep new household cloud features off, and avoid sending invitations, placing calls or making purchases during this local test.

## Start on this PC

1. In Android Studio choose **File → Open** and select `C:\ConceptLab\Projects\homi`. Open the Flutter root containing `pubspec.yaml`. Keep the existing local Android host, assets and private configuration in place. The source repository alone omits those files.
2. In **Tools → Device Manager** start a spare virtual phone such as **Medium Phone API 36.1** or create a fresh phone. Choose it as the run target. Use a separate emulator if the device has a Play or release copy of Homi. Debug uses the same package name with a different signing key. Never accept a prompt to remove a copy that holds your data.
3. Select **Homi Household OS** in the toolbar and click **Run ▶**. If the profile is missing, reopen the project or choose **Run → Edit Configurations → + → Flutter**. Set the Dart entrypoint to `lib/main.dart` and **Additional run args** to `--dart-define=HOMI_HOUSEHOLD_OS=true`. Stop and run again after changing build flags. A hot reload cannot change them.
4. On a new install tap **Get started → Continue → Continue → Use Homi on this phone**. You can decline notifications on the first run and enable them later. On an existing test install go straight to **Overview**.
5. Check for **Search**, **Calendar** and **Ask Homi**. On **Supplies** look for **Shopping**, **Storage**, **Cooking**, **Import** and **Scan**. Missing links usually mean the default launch profile was selected. The new profile omits optional Places credentials. Leave `HOMI_HOUSEHOLD_CLOUD` off even if you sign in.

If the emulator drops back to its launcher after installing, let Android finish updating the package and launch Homi again. On this PC the emulator was slow while compiling a release bundle. If the app repeatedly exits, capture the failure and preserve the installation for investigation.

From the Flutter root you can also run `flutter devices`, then `flutter run -d <emulator-id> --dart-define=HOMI_HOUSEHOLD_OS=true` using the ID shown for your test emulator. For troubleshooting see [Android Studio run configurations](https://developer.android.com/studio/run/rundebugconfig) and [Android app signing](https://developer.android.com/studio/publish/app-signing).

## Follow one item through Homi

Start with no existing Milk in Storage. This test makes it easy to spot double counting.

| Step | Action | Expected result |
|---|---|---|
| 1 | **Supplies → Shopping → New list**. Name it Weekend, save, choose **Paste**, enter `2 L Milk` and tap **Add items**. | Milk shows as outstanding. |
| 2 | Tap the Milk row, choose **Purchased → Confirm purchase**. | Two litres await receipt. Storage has no new Milk yet. |
| 3 | Tap the row again, choose **Receive into storage**, choose an area such as Fridge and **Confirm receipt**. | The row shows 2 received. **Supplies → Storage** contains 2 L of Milk. |
| 4 | Stop Homi, run the same profile again and check Storage. | The batch persists. The completed line cannot be received a second time. |
| 5 | **Supplies → Cooking → Add recipe**. Name it Milk test, use two servings, enter `500 ml Milk` as the only ingredient and enter a short method. Save. Open it with the same serving count. | Homi can match the milk in litres to the ingredient in millilitres. |
| 6 | **Plan a meal**, choose today and save. Open **Overview → Calendar**, then reopen the planned meal in Cooking. | The meal appears on the calendar. Planning leaves 2 L in Storage. |
| 7 | Choose **I've cooked this**, check that the actual amount is 0.5 L and tap **Record cooking** once. | Storage now holds 1.5 L. The planned meal is recorded. The batch history explains the change. |
| 8 | Open the batch and choose **Replenish**. Choose a list, then check its new quantity. | The list is updated. Buying and receiving remain separate steps. |

## Explore the rest of Supplies

- **Shopping** also accepts **Add item** or one line per item via **Paste**. Try quantities, notes, groups, reordering, **In trolley**, **Unavailable**, **Reopen**, **Substituted**, a partial purchase and a partial receipt. Item actions depend on its current state. Try **Copy**, **Share**, **Reuse** and archive. Cancel the system share sheet during testing. Repeat reminders prompt you to reuse a list.
- **Storage → Add stock** lets you set a storage area, optional amount and unit, low threshold and expiry. Different batches can have different dates. Open a batch to use **Bought more**, **Used some**, **Finished**, **Discarded**, **Running low** or **Move or correct**. **Move from Supplies** is an explicit migration of existing items. Only try this on disposable test items.
- **Scan → Enter digits** works without a camera. Try `4006381333931`, then **Look up on this phone**. For an unknown barcode choose Storage and save a product. Scan it again and check **Open existing batch**. **Camera** and **Gallery** need a readable barcode. Homi checks your local stock. There is no external catalogue.
- **Cooking** ranks saved recipes by available personal ingredients. Check **Preferences**, **Favourites**, **Surprise me**, serving changes, **Add missing ingredients** and the next seven days of meal plans. Review the amounts before recording actual use. Surprise me chooses a saved recipe.
- **Import → Paste or type** accepts a receipt. On a separate run, paste the sample below. **Camera** and **Photo or PDF** extract text on the phone. The PDF limits are five pages and 12 MiB. Correct the text, remove private information and choose **Review delivery**. Check the reference, currency, date and store. Exclude delivery, refund and cancelled lines, and correct any substitutions. Tap **Confirm received goods**, optionally select **Record this total as a paid grocery expense**, then choose **Review → Receive goods**. Only the milk should enter stock. The optional payment should be R35. Check **Import → Receipt history**. Retry the same reference to test duplicate protection. Avoid counting the same delivery through both manual receipt and import.
- From an open list choose **Receipt** to start a review for that list. Android’s share sheet can also send supported text, an image or a PDF into Homi after the app has opened. Review the content and choose a shopping list, receipt or appointment. Review is required before a save. No inbox or retailer account is connected.

```text
Shop
Invoice #A012
2 L Milk 30.00
Delivery fee 5.00
Total 35.00
```

### Try the same PDFs used for this release check

On this PC the four fictional inputs are in `build\receipt-fixtures`. Drag one onto the separate emulator, open **Supplies → Import → Photo or PDF** and select the filename in Downloads. If Android previews the file, go back and choose the filename below the thumbnail. The samples can be recreated with `node tool/maestro/make_receipt_fixtures.js`.

| File | What to check |
|---|---|
| HomiReceipt.pdf | **Check the text** should contain Milk and 30.00. Choose **Review delivery** and check the quantity is 2 L even if the scan says `2L`. Use Back to avoid adding it to the previous test. |
| HomiBad.pdf | The file is deliberately incomplete. No items should be received. |
| HomiLong.pdf | Six pages exceed the five-page limit. The app should still respond. |
| HomiLarge.pdf | One byte over 12 MiB. Check the original stock is unchanged. |

## Overview, Tasks and Home

| Where to go | What to try | What Homi does |
|---|---|---|
| **Overview → Search** | Search for Milk, a task, a saved product or a cupboard. Tap a match. | Finds accessible records and opens supported sources. Health, handovers, documents and receipts stay out of general search. |
| **Overview → Ask Homi** | Tap **Dinner**, **Today**, **Bills due** or **Prepare for holiday**. Try `Add bread and rice to shopping`, `Add task check bins` or a follow-up such as `without milk` after Dinner. | Uses local keywords, saved recipes and records. Review the suggested action before saving. Ingredient exclusions match text. This is a limited assistant without an external AI model. |
| **Overview → Calendar** | Use **Event** to add a one-off or repeating entry. Leave start time empty for an all-day event. Use **Capture → Paste text** with `School event 2027-02-12 15:30`. Review the date, time and title. | One draft is suggested. Compare Agenda, Day, Week and Month. Filter via **All**. Tasks, routines, expiry, warranty, loans, bills, meals and dated records appear as applicable. Times follow the device clock. Google Calendar sync is off. |
| **Overview** suggestions | Create low stock or an unfinished list. Open the three-dot menu on a suggestion. | Up to three prompts link to their source. Snooze for four hours, dismiss until changed, or choose Preferences. |
| **Tasks → Projects & modes → Add record** | Add a project, deadline, person and budget. Open it to add tasks and create a shopping list. | Ticking a linked task updates Tasks. Open the list via **Shop**. The budget is a record of intent. |
| **Tasks → Projects & modes → Start a household mode** | Pick Holiday, Moving, Hosting, Power outage or Emergency. Save, reopen the project and choose **Use checklist**. | Review the suggested tasks before creating them. These are project templates. They do not switch devices or contact anyone. |
| **Tasks → Responsibilities** | Use **Add record**. Try Bins, rotation `Sam, Pat`, a date and weekly repeat. Mark Sam temporarily unavailable. | Check who is next. **Completed** records the turn. **Someone else did it** lets you record a substitute. Inspect the history. These are local names without linked accounts. |
| **Home → Save for Later → Save an item** | Add a product, price, store, observed date, optional photos, link, savings target and priority. Open it and **Compare another price**. | Compare observations. Use **Add to list**, **Received into storage**, **Add as asset** or **Record expense** only for the relevant next step. There is no live price feed. |
| **Home → Expenses → Add expense** | Add two monthly ZAR items of R500 and R699 due in the same month. Start with both unpaid. Open one and tap a payment date. Tap again to reverse it. | With no other ZAR expenses the month totals R1,199. Paying one date affects just that occurrence. Check Calendar, **Monthly target**, **Change amount** and the next 12 months by currency. No funds move. |

### Home → Home records

Use **Add record** inside the category. Open a saved record to inspect its actions.

| Category | What to test |
|---|---|
| **Assets & Find my things** | Save a drill, room, cupboard, serial number, proof photo, warranty and service dates. Add a borrower and return date. Search Overview by name or location. Use **Returned** to close the loan. Try **Link a Home item** if an older Home item exists. Review **Export selection** and cancel before sharing. |
| **Vehicles** | Add mileage, service interval, service and licence dates, insurance and service or tyre history. Check both dates in Calendar. The mileage is entered manually. |
| **Pets** | Record food, vet, carer, feeding instructions and a next care date. Test **Buy food** and inspect **Sitter preview**. |
| **Directory** | Add a fictional supplier, service category, contact details and service history. Call, email and web links open external apps. Cancel without contacting anyone. |
| **Documents** | Add a title, photo, HTTPS link and note. Reopen the photo. This is a private local reference, without a dedicated encrypted document vault. |
| **Personal health** | Use a fictional appointment, medication, prescription renewal or first-aid note. Check that the entry stays out of Overview search, general calendar and suggestions. A private reminder can still be requested. Do not use real medical information during testing. |
| **Handovers** | Enter only instructions and contacts intended for the recipient. Choose **Preview and share** and cancel. An exported copy can be kept by the recipient. This is also available from People when that page is accessible. |
| **Preferences** | Control stock, shopping and calendar suggestions, set quiet hours and restore dismissed suggestions. **Preview private records for export** can include financial records. Photos, health, reminder settings and shared records are excluded. Cancel without forwarding. |

## Permissions and multi-person testing

- **Top-right account avatar → Homi & account → Notifications** controls the device master switch, Android permission, Household attention, Tasks & routines, Calendar reminders, Nearby reminders, People, Homi updates and Service & security. The two new switches are separate. Allow notifications to test them. Put a personal event a few minutes ahead outside quiet hours. Android can defer inexact reminders. Tap the alert and check it opens Calendar. Disable Calendar reminders and check the next event remains in Calendar without an alert. Coincident personal reminders use one generic alert. Quiet hours default to 21:00–08:00.
- **Supplies → Smart Reminders** appears for a verified signed-in profile. With consent, create an outstanding shop item first. Use **Save this place** at a safe location, review the disclosure, grant the required Android permissions and select Shopping, a task or a saved item. For shopping, use a matching store name or a list without a store. Leave and re-enter the area. Stay within about 200 m for about two minutes with Homi running. Test the notification and snooze options. **Limits** defaults to four hours between alerts and two per day. Remove the place afterwards. Background location here is separate from sharing your location with People. Delivery after termination, reboot and battery restrictions still needs real phones.
- **People** retains the existing signed-in household, trusted contacts and consent-based sharing journeys. These can use live services. Use only authorised test identities. A verified sign-in alone does not enable the new shared tools.
- **For a later, approved shared test** use two verified accounts on two devices in one test household. Check **People → Noticeboard** with pins, acknowledgements and named votes, shared lists with **Assign** or **I'll get it**, shared receipts and cooking, shared saved descriptions and events, and limited access to selected bills or handovers. Check that an unselected person is denied and that expiry, revocation and leaving remove access. Reconnect and retry an interrupted receipt from Supplies exactly once, then compare both devices. Keep these controls off against the current production backend.
- **No local menu exists** for a general automation builder, device controls, an external AI chat or voice service, mailbox forwarding, automatic retailer imports, Google Tasks or live Google Calendar sync. The available automatic behaviour consists of record-based suggestions, projections, reminders and reviewed actions.

## What to report

Repeat a local entry in airplane mode, reopen the app, restore connectivity and check that the entry appears once. Try a compact screen, larger Android text and TalkBack. Check that cancelling a form, denying a permission and choosing an unreadable file leave earlier records intact. For a failure, record the app version, device, Android version, account mode, steps, expected result and actual result. A screenshot with fictional data helps. Keep credentials, logs containing personal details and signing keys private.

See the [release record](releases/0.14.0.md) for the measured results, remaining engineering work and approval sequence.
