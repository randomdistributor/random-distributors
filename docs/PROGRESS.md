# Progress log

Tracks what's built and what's next, so work can resume cleanly.

## Phase 0 — Planning ✔
- Requirements captured in [`SPEC.md`](SPEC.md).
- Data model + screens reviewed and approved (mockups signed off).
- Stack chosen: Flutter apps + React admin + Supabase, all free tier.

## Phase 1 — Backend foundation (in progress)
- [x] Project scaffold, README, .gitignore
- [x] Spec + data model docs
- [x] `0001_schema.sql` — tables, enums, constraints (incl. MOQ/carton, ledger)
- [x] `0002_rls.sql` — the privacy wall (Row Level Security)
- [x] `0003_functions_views.sql` — margin resolution, buyer catalog view, wallet, settlement
- [x] `0004_seed.sql` — demo data for local testing
- [x] Git repo initialized (branch `main`; files staged, not yet committed)
- [ ] **Verify migrations apply cleanly against a real Supabase project** (no local
      Postgres/psql on this machine, so the SQL is reviewed but not yet executed)

## Phase 2 — App scaffolding
Decision: **all-Flutter** (buyer app, supplier app, admin web) — no React/Node. Admin is a
Flutter Web build opened in a desktop browser.

- [x] `admin/` Flutter Web panel scaffolded, builds & runs (`flutter build web` clean).
      Screens: login (admin-only, role-checked), dashboard (live counts), suppliers,
      buyers, products (with MOQ/carton), margins (rules + live preview), payments
      (auto-posts to ledger), orders (list), settings (System identity).
      Config in `admin/lib/config.dart` (Supabase URL + anon key baked in; override via
      --dart-define). Run: `cd admin && flutter run -d chrome`.
- [x] Account provisioning: `admin-provision` Edge Function (create login by mobile + PIN,
      reset PIN) written; admin Suppliers/Buyers **Add** now collects mobile + PIN and
      calls it, with a per-row **Reset PIN** action. **Needs deploying** via the Supabase
      dashboard (see `supabase/functions/README.md`).
      Login model: mobile + PIN, mapped internally to `<mobile>@randomdistributors.app`
      (no SMS provider needed). WhatsApp OTP is a later addition.
- [x] All three apps hosted on the AWS Lightsail server (65.2.193.235, Ubuntu 24.04, nginx,
      alongside screener.randomai.in and stats.randomai.in), auto-deployed on every push to
      `main` (`.github/workflows/deploy.yml` builds, then rsyncs as the restricted user
      `deploy` using the repo secret `DEPLOY_SSH_KEY`). nginx site: `deploy/nginx-distributor.conf`
      → `/etc/nginx/sites-available/distributor`; Let's Encrypt cert via certbot (auto-renews).
      Repo: github.com/randomdistributor/random-distributors (renamed from
      `randomdistributor.github.io` in Dec 2026 — GitHub won't turn Pages off for a repo with
      that special name — and Pages then turned off, so the old address no longer serves).
      - Admin:    https://distributor.randomai.in/
      - Buyer:    https://distributor.randomai.in/buyer/
      - Supplier: https://distributor.randomai.in/supplier/
- [x] Daily Supabase keep-alive workflow (`keepalive.yml`) to avoid free-tier pausing.
- [x] Order detail in admin (items with both prices) + confirm/reject the buyer's
      checkout payment (`0005`, `confirm_payment` RPC)
- [x] Settlement UI in admin — order detail has a Settlement section (`0009_settlement.sql`):
      per-supplier ordered / dispatched / buyer-received figures from `settlement_preview`,
      payout / buyer credit / margin totals, and a **Settle order** button (blocked until the
      buyer has confirmed every dispatch). `settle_order` now refuses to run twice; buyer
      receipt confirmation marks the dispatch received and can't be repeated; suppliers can
      no longer read the `settlements` table (it held buyer-side amounts).
- [x] Order status auto-advance on dispatch (`0010_dispatch_status.sql`): supplier order and
      buyer order move to partially / fully dispatched from actual quantities.
- [x] Order cancellation + stock restore (`0011_cancel_and_stock.sql`, **needs applying**):
      admin order detail has a **Cancel order** button (only before anything is dispatched).
      `cancel_order` puts every ordered unit back in stock, reverses the buyer's checkout
      charge, rejects a still-pending payment (confirmed payments stay as wallet credit) and
      closes the supplier orders. `settle_order` now also returns ordered-but-never-dispatched
      quantity to stock.
- [x] Dispatch and receipt rework (`0012_dispatch_guard.sql`, **needs applying**): supplier must
      upload transport copy + bill and can only send what is left; buyer sees the transport copy
      and records the quantity that actually arrived (with a note); admin order detail shows each
      dispatch with both documents and sent vs received. Not yet tried on screen.
- [ ] **Open decision:** who bears a short receipt (today the System: supplier is paid on
      dispatched, buyer charged on received).
- [ ] **Open decision:** how goods physically reach the buyer (via the System, direct, or own
      transporter). A transport copy usually prints sender and receiver names.
- [x] Each app keeps its own login session (`rd-admin-auth` / `rd-buyer-auth` /
      `rd-supplier-auth`). All three share one origin (distributor.randomai.in), so
      before this, logging in to one app silently switched the others to that user.
- [x] Buyer order detail lists what each dispatch contains and has a refresh button;
      checkout shows the real reason an order fails.
- [ ] Product image upload (Supabase Storage bucket `product-images`)

### Payment flow (0005) — buyer submits at checkout, admin confirms
- Buyer checkout captures mode + amount (partial allowed) + optional wallet credit;
  `place_order` records a **pending** payment linked to the order.
- Ledger posts only when a payment is **confirmed** (admin). Standalone admin payments
  (no order_id) default to confirmed and post immediately to the party's wallet.
- Buyer order detail shows payment status; buyer Wallet is now a full ledger.

### Buyer app (Flutter) — core built
- [x] Scaffold apps/buyer (android + web); builds clean, runs (web verified loading).
- [x] Login (mobile + PIN → internal email mapping), catalog (buyer_catalog, image grid,
      brand/category filters, search), product detail (MOQ/carton-aware stepper), cart,
      checkout (place_order RPC + payment info), orders list, order detail with
      dispatch view + confirm-receipt, wallet (balance + ledger history).
- [ ] Try end-to-end once a buyer is provisioned + a product/margin exist.
- [ ] Build Android APK for real-device testing.
- [ ] Product images (needs Storage bucket + upload in admin/supplier apps).
- [ ] `apps/buyer/` Flutter: catalog, product detail (MOQ/carton), cart, checkout, orders,
      receipt confirm, wallet
- [x] `apps/supplier/` Flutter (android + web): mobile+PIN login, My products with
      **image upload** (Storage bucket `product-images`), add/edit product (MOQ/carton),
      incoming "System" orders, supplier order detail, **create dispatch** (short supply +
      copy/bill upload to `dispatch-docs`), account (balance + ledger). Builds clean.
      Migration `0006_storage.sql` creates the buckets + policies. Preview port 5002.
- [ ] FCM push wiring
- [ ] WhatsApp Business Cloud API integration (Edge Function)

## Open items to confirm with the user
- Supabase project created? URL + keys needed for Phase 2.
- Storage: start on Supabase Storage (1 GB) with on-upload compression; move to
  Cloudflare R2 only if image bandwidth/size demands it.
- iOS timing (Apple Developer account ~$99/yr) — Android first regardless.

## Notes / decisions
- RLS is the load-bearing security control. Any new table that holds supplier- or
  buyer-identifying data MUST get an explicit policy before it ships.

### Notifications — Phase 1 (in-app) done
- `0008_new_product_notifications.sql`: `buyers.notify_new_products` opt-out flag,
  `notifications.read_at`, and a SECURITY DEFINER trigger that queues one
  notification per opted-in active buyer when a product is added. Buyers can mark
  their own notifications read (new RLS update policy).
- Buyer app: bell icon with unread badge → "New products" feed (image, live price,
  time), tap opens the product. Opening the feed clears the badge.
- Admin: buyer edit has a "Notify about new products" toggle.
- Design note: the trigger only *queues*; senders drain the queue. Phase 2 (FCM push,
  needs Firebase + APKs) and Phase 3 (WhatsApp digest, paid + template approval)
  plug into the same table without schema changes.
- Payload stores only the product reference so images uploaded after the insert
  still appear (feed reads live data from `buyer_catalog`).
