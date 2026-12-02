# New-order push notifications

When a rep raises an order, the phones of **that rep's sales manager** and of
**the GM** ring with a Firebase notification (2 Dec 2026). Tapping it opens the
order's review screen, where it can be approved.

## How it fits together

```
rep's app ──POST Sales Order──▶ ERPNext
                                 │  manna_push_new_order (After Insert)
                                 │  picks the team's managers + the GM,
                                 │  reads their phones from Manna Push Device
                                 ▼
                     Cloudflare Pages  /push/send  (client/functions/push/send.js)
                                 │  signs with the Firebase service account
                                 ▼
                     Firebase Cloud Messaging ──▶ manager's / GM's phone
```

| Piece | File |
|---|---|
| Phone registers its token (managers and GM only), forgets it on sign-out | `app/lib/services/push_service.dart`, `Api.registerPushToken` |
| Token store + settings doctypes | `app/server/push_doctypes.json` |
| Register API Server Script `manna_push_register` | `app/server/push_register.py` |
| Sales Order **After Insert** Server Script `manna_push_new_order` | `app/server/push_new_order.py` |
| Relay that talks to FCM | `client/functions/push/send.js`, `client/functions/_push.js` |

The relay is there because FCM's API needs an OAuth token signed with the
service account's RSA key, which a Server Script cannot do.

Who is rung:

- the Users whose `custom_managed_team` is the rep's team, and the user of a
  Sales Person in that team whose name starts with the team token;
- every enabled User with `custom_is_general_manager`;
- not the person who raised the order;
- an order from the **Demo** team, or for a `DEMO - ` customer, rings only
  its own team's manager, **never the GM**.

Only a new Sales Order waiting for approval rings. Editing an order, sending
a rejected order again, and Lead Orders do not.

Nothing here can fail an order: the event script catches everything and
writes failures to **Error Log** (title `manna_push_new_order …`). The last
send is summarised in **Manna Push Settings → Last Result**.

## One-time setup

The Firebase project is the CMMS app's, **`cmms-f172a`**. This app is added
to it as a second Android app.

1. **Firebase console** → project `cmms-f172a` → Add app → Android → package
   name **`com.mannagroup.fieldsales`**. Download `google-services.json` into
   `app/android/app/`. The file is gitignored, the same as in CMMS. Without it
   the app still builds but does not ring.
2. **Service account.** Use the key CMMS's server already uses
   (`FIREBASE_SERVICE_ACCOUNT` in `Manna_CMMS/server/.env`), or make a new
   one under Project settings → Service accounts → Generate new private key.
3. **Cloudflare Pages** → project `sales-dashboard` → Settings → Variables and
   Secrets → add two **secrets** (Production):
   - `FIREBASE_SERVICE_ACCOUNT`: the whole JSON, or the JSON base64-encoded
   - `PUSH_RELAY_SECRET`: a random string of at least 32 characters
   Redeploy so the function picks them up.
4. **ERPNext** (live): create the two doctypes from `push_doctypes.json` and
   the two Server Scripts (names, types and events are in each file's
   header). For the local copy, `python app/server/install_push_local.py`
   does it.
5. **Manna Push Settings**: Relay URL
   `https://sales-dashboard-cf5.pages.dev/push/send`, Relay Secret = the same
   `PUSH_RELAY_SECRET`, tick *Send push notifications*.
6. Build `--release` with the JSON in place and side-load it on the managers'
   and GM's phones. On first open they are asked to allow notifications; a
   row for each phone then appears in **Manna Push Device**.

## Checking it

- A phone registered → a row in Manna Push Device with that user.
- Raise a test order as the Demo rep → the Demo manager's phone rings and the
  GM's does not. Last Result shows `sent 1`.
- Nothing arrives → Error Log first, then the relay: `401` means the secrets
  differ, `503` means a Cloudflare secret is missing, and
  `Google refused the service account` means the key is wrong.
