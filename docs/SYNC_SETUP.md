# Setting up save sync storage (beginner guide)

Crow syncs saves through a **bucket**: a private online folder at a storage company that speaks
the "S3" protocol. You create it once, make a key that can open only that bucket, and type
five values into Crow on each device. How sync works: [SYNC.md](SYNC.md).

Recommended: **Cloudflare R2**. It has a free tier and charges nothing for downloads. Crow's
connection test checks that the storage supports safe writes, and R2 documents that it does.
**Backblaze B2** is an alternative (section B), but its support for safe writes is
unverified, so Crow may refuse it.

> Some dashboard wording below comes from Cloudflare's docs (fetched 2026-11-27). Steps marked
> *(from memory)* may look different now. Look for the closest matching button.

---

## A. Cloudflare R2

### 1. Account
1. Go to <https://dash.cloudflare.com/sign-up>. Sign up with an email and password, then
   verify the email. You do not need a website or domain.
2. In the left menu, open **R2 Object Storage**. *(from memory)* The first time, Cloudflare asks
   you to enable R2 and add a payment method (card or PayPal). That is normal even on the free
   tier: you are charged only if you go over it (see section 4).

### 2. Create the bucket
1. **R2 Object Storage** → **Create bucket**.
2. Name: for example `crow-saves`. Use lowercase letters, digits and `-` only.
3. Location: **Automatic**. Storage class: **Standard**. Do not use Infrequent Access: it
   charges for every download. *(from memory)*
4. **Create bucket**. Leave public access **off**, which is the default.

### 3. Create a key for that bucket only
1. **R2 Object Storage** → **Overview** → under **Account Details**, click **Manage** next to
   **API Tokens**.
2. **Create Account API token**. ("User API token" also works, but it stops working if your
   user is removed from the account.)
3. Name: `crow`.
4. Permissions: **Object Read & Write**.
5. Scope: choose **Apply to specific buckets only** and pick `crow-saves`. *(The exact label is
   from memory; it is the bucket picker.)*
6. TTL: **Forever**, or a date if you want it to expire.
7. Click **Create**. The next page shows the following. **Copy them now: the secret is shown
   only once.**
   - **Access Key ID**
   - **Secret Access Key**
   - the **S3 endpoint**, `https://<ACCOUNT_ID>.r2.cloudflarestorage.com`. Your Account ID
     is also on the R2 Overview page.
   - Ignore the "Token value". Crow uses the Access Key ID and Secret instead.

   If you lose the secret, delete the token and make a new one.

### 4. What to type into Crow → Settings → Sync

| field | value |
|---|---|
| Endpoint | `https://<ACCOUNT_ID>.r2.cloudflarestorage.com` (if the bucket is in the EU jurisdiction: `https://<ACCOUNT_ID>.eu.r2.cloudflarestorage.com`) |
| Region | `auto` |
| Bucket | `crow-saves` |
| Access key ID | from step 3 |
| Secret access key | from step 3 (stored in the Keychain or keyring, never in a file) |
| Path prefix | optional, e.g. `worc/`. Leave it empty unless you share the bucket. |
| Device name | e.g. `iPhone`, `Linux PC`. It is shown in conflict dialogs, so make each one different. |

Then tap **Test connection**. It must say OK before sync turns on. Enter the same values on
every device, except the device name.

---

## B. Backblaze B2 (alternative, may be refused)

1. Sign up at <https://www.backblaze.com/sign-up/cloud-storage>. *(from memory)*
2. **Buckets** → **Create a Bucket**:
   - Name: it must be unique across all of B2, e.g. `crow-saves-<random>`.
   - Files: **Private**.
   - Default encryption and Object Lock: off.
3. The bucket's page shows **Endpoint**, e.g. `s3.us-west-004.backblazeb2.com`.
   - Crow's Endpoint is `https://s3.us-west-004.backblazeb2.com`.
   - Crow's Region is the middle part, `us-west-004`.
4. **Application Keys** → **Add a New Application Key**:
   - Name: `crow`
   - Allow access to Bucket(s): your bucket only
   - Type of Access: **Read and Write**

   B2 shows **keyID** and **applicationKey** once. These are Crow's access key ID and secret.
5. Enter the same fields as in section A.4, then **Test connection**. If it says the storage
   "does not support safe writes", B2 cannot be used yet. Use R2 instead.

---

## C. Cost

Crow keeps up to **3 versions of each world**, plus any pinned conflict copies (see SYNC.md
GC). The space a world uses is about its folder size times 3. World folders seen so far range
from 10 MB to 600 MB.

| your worlds | bucket use | R2 cost / month |
|---|---|---|
| 3 small worlds of 50 MB | ~0.5 GB | $0 (free tier) |
| 1 big 600 MB world + 3 small ones | ~2.3 GB | $0 |
| 5 worlds of 600 MB | ~9 GB | $0 (close to the limit) |
| 10 worlds of 600 MB | ~18 GB | ~(18−10) × $0.015 = **$0.12** |

- **R2 free tier, each month:**
  - 10 GB-month of Standard storage
  - 1 million Class A operations (uploads and lists)
  - 10 million Class B operations (downloads and reads)
  - downloads are free
- **R2 beyond the free tier:** $0.015 per GB-month, $4.50 per million Class A operations,
  $0.36 per million Class B operations.
  - Operations do not matter for Crow. One sync is a few requests; a 600 MB upload is about
    40 parts.
- **B2** *(from memory)*: the first 10 GB are free, then about $6 per TB per month. Downloads
  are free up to 3× what you store.
- **Time matters more than money.** The whole world is uploaded each time: a 600 MB world over
  20 Mbit/s upload takes about 4 minutes.
- **Spending cap:** *(from memory)* Cloudflare can email you when usage reaches a level you
  choose, under **Manage Account → Billing → Notifications**. Set one at $1 if you want peace
  of mind.

---

## D. Try it with the Crow Test App first

Do this before syncing any real Minecraft world.

1. Install **Crow Test App** from Crow on the iPhone. Open it, tap a few times, close it.
2. In Crow, open Sync settings, enter the values from section A.4, and **Test connection**.
3. Tap **Sync now** in the Test App's page. In the Cloudflare dashboard, open the bucket. You
   should see `crow/v1/crow-test-app.progress/main/head.json` and a `snapshots/` folder.
4. On the PC, set up Crow desktop with the same values (a different device name) and sync. It
   creates `~/crow-test-saves/progress.json` with the phone's numbers.
5. Change `taps` in that file and sync. Open the Test App from Crow on the phone: Crow pulls
   first, and the new number shows.
6. **Make a conflict on purpose:**
   1. Turn on airplane mode on the phone and open the Test App once.
   2. Edit the file on the PC and sync it.
   3. Turn airplane mode off and sync the phone.
   4. Crow must show the conflict screen with both devices' times. Try each choice.

When all of this behaves, try Horizon with a **copy** of a small world before your main one.

---

## E. If something goes wrong

- **"Check your key" (403):** the key is wrong, expired, or not allowed on this bucket. Make a
  new token (section A.3).
- **"Does not support safe writes":** that storage cannot be used; switch to R2.
- **Lost a world:** Crow keeps the last 3 local backups before every download, under
  Settings → Sync → Backups. The bucket keeps the last 3 versions and pinned conflict copies
  under the app's **Older versions**.
- **Revoke access:** delete the token in R2 → Manage API Tokens. Synced data stays in the
  bucket.
