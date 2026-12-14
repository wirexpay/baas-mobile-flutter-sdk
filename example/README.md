# Wirex Mobile SDK — Flutter example

A Flutter app (Dart) that exercises **every surface** of the SDK — card **Reveal**, card **Collect**,
the **3-D Secure** step-up and **Wallet** top-up (Apple Pay / Google Pay).

The Wirex Mobile SDK is **one package** — `wirex_mobile_sdk` — carrying all four surfaces. A single
`import 'package:wirex_mobile_sdk/wirex_mobile_sdk.dart'` brings Reveal, Collect, 3-D Secure and
Wallet top-up.

## Install & run

```sh
flutter pub get
flutter run
```

The package is resolved from pub.dev (`wirex_mobile_sdk: ^0.4.7` in `pubspec.yaml`).

## Configure at runtime

Nothing is compiled in. The **Config** screen is a per-field editor over `LiveConfig`, the single store
every surface reads live — type a value and the next call picks it up, no rebuild. It holds:

- the **environment** (`test` / `production`), which drives the card surfaces' `testMode` — a side,
  never a URL; the SDK holds both addresses;
- integration parameters — chain id, user email, user wallet, card id, cardholder name;
- secrets (bearer, step-up action token), held in memory only and never persisted or logged.

The Wallet surface takes the same environment name from the Config screen.

## The surfaces

The app opens on a list of its screens in three groups: Setup, Cards, and Trade and Crypto. A tap on a
row opens that screen, and the back arrow or the system Back returns to the list. Reveal, Collect and 3DS
close on the way back, so their capture protection covers only the open screen. The other screens keep
their state until the app quits.

| Screen | What it shows |
|---|---|
| **Config** | a per-field editor for the environment, integration parameters and secrets, shared by every surface |
| **Reveal** | the cardholder's own PAN / expiry / CVV / PIN as native platform views |
| **Collect** | a sealed form that tokenizes an external funding card at the acquirer |
| **3DS** | paste a top-up orchestrator URL → the issuer challenge, and the outcome |
| **Wallet** | the hosted Apple Pay / Google Pay checkout (paste a provider block, build a quote — legacy tokenise flow) |
| **Trade** | a stock or coin trade: Account, Catalog, Quote, Trade and Open orders, signed by a test user's key |
| **Crypto** | a send to an address on any network, and the account's deposit addresses: Balances, Send, Pending and Deposit |
| **Appearance** | restyle every sealed surface at once — presets or a pasted token document |

The field contract is the same across the React Native / iOS / Android examples — see
`../PARTNER-CONFIG.md`.

> A revealed value is a native view; on the iOS Simulator the capture-proof layer renders blank (PCI
> protection, not a bug). The Apple/Google Pay sheet needs a real device; the checkout still arms.

## Run a trade or a send

The Trade and Crypto screens sign with a test user's exported private key. Use a test user only, and keep
amounts small: on `production` each screen refuses a trade or a send worth more than 10 USD. On Arc the SDK
reads Circle's fee again when it funds a buy, up to 5 USDC, so the Trade cap counts that largest fee: a production
buy on Arc is at most 5 USD.

The Crypto screen counts a send at its amount, then at what leaves with the fee, at `Send` and `Resume`.
USDC, USDT and WUSD count at face value, EURC and WEUR at 1.25 USD, and any other token is refused.
It holds its quotes in memory only. After a restart, `Load pending` still lists an open send. A row
with no held quote shows "no quote held for this send" and cannot resume.

Fill in `environment`, `chainId`, `companyId`, `baasApiUrl` and `ownerKey` on the Config screen. The key
stays in memory only. A seed link fills every field but `ownerKey`. A change on the Config screen builds a new
`WirexTrade` and `WirexCrypto`; a call that still runs keeps the bearer, the host and the key it started with.

The app gets its bearer from the key. It signs the login message and calls
`POST /api/v1/user/authorize` at `baasApiUrl`, which must be set. A `bearer` pasted on the Config screen
wins over the login.

With a `bearer` and no `ownerKey`, the Trade and Crypto screens read only. They read the account, the catalog, a
quote, the open orders, the balances, the pending sends and the deposit addresses. The example refuses the
set-up, `Execute`, `Send` and `Resume` before it asks the SDK. It takes the owner's address and the chain from
the bearer's claims, so `chainId` can stay empty. It never shows the token.

`Read account` also draws the investment account as bars of USD value: each holding, largest first, then the
cash.

`Load catalog` also shows each symbol's price in USD and its 24-hour change, with a filter for stocks and coins. A
tap on a symbol fills the quote and draws its daily closes over 30 days under its row. These numbers do not come
from the SDK. They come from the BaaS API, with the same bearer: `GET /api/v1/rates` for Wirex's price (one
`tickers` per symbol), `GET /api/v1/config/tokens` on Base for the asset each token follows (ABTC follows BTC), and
`/api/v1/markets/...` for the change and the closes. The markets route answers in CoinMarketCap's format and
refuses more than 100 symbols at a time, so the example asks for 50 at a time. A stable
derivative (ANZD follows NZD) has a price but no change or chart. A failed read shows `prices: …` above the list
and leaves the symbols.
