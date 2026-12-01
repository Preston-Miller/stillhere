# Stillhere: first paid advertising test

Prepared November 23, 2026. Planning document; no campaigns launched.

Owner decisions: $19.99 one-time price; $100 total initial test budget. Actual spend requires a separate go-ahead.

## Recommendation

Start with one tightly targeted Google Search campaign. People searching for an offline AI assistant or offline emergency reference have already expressed a need; test whether that demand exists before paying to introduce the category to a broad social audience. This is a hypothesis, not a guarantee that Google will be cheaper: use real keyword estimates and early conversion data. Meta is the next test if search volume is too low or if demonstrating the product visually is necessary.

## Before spending

1. Verify $19.99 is the amount actually charged by live Stripe and that the website, receipt, and ad claims match. The owner confirmed $19.99; the live site displays it. Do not assume sandbox settings describe live Stripe.
2. Verify a real end-to-end purchase and delivery, including correct charge, download, first-time setup and both supported operating systems. Confirm Apple notarization/signing and Windows installer behavior as applicable. Current status is unverified.
3. Confirm that the final landing page accurately describes the shipped product, its offline setup, system requirements, geography and licenses for all bundled content. Guides in Final_Sources are not proof that an installer contains them or that redistribution rights are cleared.
4. Set up and test purchase conversion tracking and the applicable privacy/consent experience. The current code uses Vercel Analytics and strips URL query strings; it does not visibly include Google Ads or Meta purchase tags. Confirm production deployment and actual tag behavior independently.
5. Set a $100 total campaign budget and explicit dates, targeting and stop conditions before enabling billing or publishing. The owner chose $100 for planning; launching still requires a separate go-ahead.

## Account state observed

- Google Ads: signed in as Preston's Google account; a new Google Ads signup was initiated and the business name and website were entered in the setup form. Account setup is incomplete; no campaign, billing or launch was verified. Google states that confirming the site asks it to scan and use images; review site asset rights and Google terms before continuing. The live domain loads in browser.
- Meta: an existing Preston Miller ad account is visible. Account Overview reports zero active campaigns, and asks for a Facebook Page and payment method before publishing. Whether the account should be used for Stillhere and whether a Stillhere Page already exists have not been established. Do not modify existing business assets without confirming the right account.

## Google Search campaign draft

- Campaign: Stillhere — Offline preparedness — Search.
- Landing page: https://www.stillhereoffline.com/ (verify final page before launch).
- Geography: United States initially, since the site describes US state maps; refine after confirmation. Language: English.
- Network: Google Search; review Search Partners and Display expansion and disable if a controlled Search-only test is desired and options are available.
- Device: prioritize desktop because the product is for Mac and Windows. If phone traffic is allowed, make it clear customers install on a computer and check whether the purchase-to-computer handoff works.
- Start with a small set of phrase/exact-match keyword candidates, subject to Keyword Planner data: "offline ai assistant", "offline ai for computer", "offline emergency guide", "offline survival guide", "offline emergency preparedness app". These are hypotheses; volumes, CPC and eligibility are unknown. Search ads can still match close variants: review actual search terms.
- Consider negatives after inspecting intent: free, jobs, courses, online chatbot, phone, iPhone, Android. Check each against actual product and avoid excluding valuable searches by accident. Do not bid on current disaster names or exploit a sensitive event.
- Bid: use a conservative strategy compatible with the account and tracking state; choose after reviewing actual CPC estimates. Avoid assuming conversion-focused bidding will work well with little data.

### Responsive search ad — draft headlines (30 characters or fewer)

- Offline AI for Your Computer
- Emergency Guides Offline
- Maps That Work Offline
- AI, Guides & Offline Maps
- Prepare Before You Need It
- One Purchase, No Subscription
- Works Without Internet
- Stillhere for Mac & Windows
- Keep Answers Close at Hand
- Download While You're Online
- Offline Emergency Resources
- Set Up Once, Use Offline

### Draft descriptions (90 characters or fewer)

- Offline AI, emergency guides and maps for your computer. Set up while online.
- Prepare for outages with guides and maps saved on your Mac or Windows PC.
- Ask questions, browse guides and use downloaded maps without an internet connection.
- One-time purchase. Check computer requirements and set up before you need it.

Google can combine headlines and descriptions in different orders. Claims must remain accurate in any combination. The owner selected $19.99; add it to an ad only after verifying the live Stripe charge matches.

## Measurement design

- Optimize around confirmed paid purchases, not checkout visits or download button clicks. Track checkout starts separately as diagnostic signals.
- Only trigger purchase after server verification of a paid Stripe session; use actual amount and currency. Avoid counting a failed payment, free visit, refund or arbitrary /download page view as a sale.
- A receipt URL can be revisited. Use a unique, non-sensitive order identifier to deduplicate purchase events; never expose the Stripe checkout session ID or receipt URL as a third-party page URL, referrer, analytics property or transaction ID because the URL is a download entitlement. Use an opaque separate ID and ensure tracking scripts cannot see the secret-bearing URL.
- Verify browser privacy, consent, ad blockers, redirects and duplicate tags; conversion measurement is not expected to capture every actual purchase. Reconcile platform estimates against Stripe's paid orders, and define how refunds affect results.
- Validate events on a test environment using test data and Google Tag Assistant before deploying. Do not send real customer personal data to ad platforms without appropriate setup and authorization.

## Economics and testing

Estimate contribution per order = selling price minus payment processing, taxes collected as applicable, delivery/support cost and expected refunds. Break-even purchase rate = cost per click / contribution per order. Example only: if contribution were $40 and a click cost $1, break-even conversion rate would be 2.5%; neither figure is an estimate for Stillhere. Low traffic and few purchases make early results noisy.

Suggested structure: one Search campaign, $100 campaign total budget and a 14-day window, if the account offers the campaign-total-budget option. Google says eligible Search campaigns can use a fixed total budget, with specific start and end dates, and will not be billed above that campaign total. This is a campaign limit, not a guaranteed tax-inclusive account-wide cap; confirm billing, taxes, eligibility and all other campaigns before launch. Total-budget campaigns have no daily cap and may spend unevenly. Do not use an average daily budget as a substitute for a firm $100 cap. If total budget is unavailable in the signup workflow, do not activate the campaign until another enforceable limit is verified and approved. Monitor actual spend, conversions, search terms and the end date.

At $19.99 per sale, $100 ad spend requires at least six sales to exceed ad spend on gross revenue alone ($119.94); payment fees, refunds, taxes and support increase the break-even number. This is not a sales prediction.

## Meta follow-up

If chosen later, verify the correct business account, create or connect a Stillhere Facebook Page, complete payment setup, configure website purchase events with consent and deduplication, and test a short product demonstration against a static image. A Page may be public and submitting an ad can incur charges; obtain explicit go-ahead for those actions. Google and Meta attribution models differ, so use one campaign at a time initially and compare against actual sales.

## Sources

- Google Ads account creation: https://support.google.com/google-ads/answer/6366720
- Google Search ad specifications: https://support.google.com/google-ads/answer/17092074
- Google conversion setup: https://support.google.com/google-ads/answer/16560108
- Google transaction ID deduplication: https://support.google.com/google-ads/answer/6386790
- Google campaign total budgets: https://support.google.com/google-ads/answer/15137812
- Google daily budget limits: https://support.google.com/google-ads/answer/10486637
- Google sensitive events policy: https://support.google.com/adspolicy/answer/16489952
- Meta Marketing API overview: https://developers.facebook.com/documentation/ads-commerce/marketing-api
