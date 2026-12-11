## 0.4.7

The first public release of the 0.4 line: Trade and Crypto, and the wallet top-up takes the user's chain.

- Install: CocoaPods trunk is read-only since 2 December 2026, so the native `WirexMobileSDK` pod comes from the Wirex specs repository. Add `source 'https://github.com/wirexpay/cocoapods-specs.git'` above `source 'https://cdn.cocoapods.org/'` in `ios/Podfile`.
- Trade: `WirexTrade` buys and sells stocks and coins from the user's account, on Base or Arc. `account`, `setUpAccount`, `catalog`, `quote`, `execute`, `openOrders`, `resume` and `dispose`, with an `onStep` listener for each step and `WirexTradeError` for each failure.
- Trade: the host signs. `WirexTradeSigner.signPersonal` gets a 32-byte hash and answers its 65-byte signature; the key never crosses the bridge. `WirexTradeTokenProvider` supplies the bearer.
- Crypto: `WirexCrypto` sends from the user's main account over a direct transfer, CCTP, rhino.fi or Across, and gives deposit addresses by family. `balances`, `quoteSend`, `send`, `resumeSend`, `sendStatus`, `pendingSends`, `depositAddress` and `dispose`, with `WirexCryptoError` for each failure. It takes the same signer and token provider as `Trade`.
- Example: a Crypto screen with the panels Balances, Send, Pending and Deposit. It refuses a production send worth more than 10 USD, and holds its quotes in memory only.
- Example: a Trade screen with the panels Account, Catalog, Quote, Trade and Open orders. It signs with a test user's key from the Config screen, held in memory only, and refuses a production trade worth more than 10 USD.
- Example: the app opens on a list of its screens instead of a tab bar, which no longer fits eight screens. A screen keeps its state after a return to the list.
- Example: the Trade screen's catalog shows each symbol's price and 24-hour change, with a filter for stocks and coins, and a tap draws a 30-day chart under the row. The numbers come from the BaaS API with the same bearer, not from the SDK: the price from `/api/v1/rates`, the change and the closes from the markets route, at most 50 symbols a request.
- Example: the holdings chart says "no USD value for the holding" when the SDK gives a holding no value, instead of "no holdings".
- Example: the diagnostic log writes the whole error line of a failed call (reason, step, route and HTTP status), as the screen shows it.
- Example: on iOS, a seed link that starts the app is applied. Before, only a link to a running app was.
- Trade: `catalog()` lists the stocks and the coins the swap route trades. It leaves out `Synthetic` tokens, the `DerivativeStable` and `DerivativeVolatile` types, the chain's USDC, and OUSD and OEUR. A quote for a symbol the catalog does not list fails with `unknown_symbol` before any request.
- Wallet: `WirexWalletCheckoutAuth.chainId` and `WirexWalletLaunchParams.chainId` take the user's chain. The page sends it as the `X-Chain-Id` of the top-up, in place of the chain of the company that the client id names. A malformed value throws an `ArgumentError`. A re-arm whose auth names no chain keeps the current chain.
- Collect: an expiry that arrives whole (autofill, a paste) is read as a date, so `12/2030` no longer becomes `12/20`.
- Example: the Trade login and the Wallet "Fetch estimate" helper use the BaaS API URL of the Config screen, and name no host of their own. An empty field is reported.
- Example: the example depends on `wirex_mobile_sdk` 0.4.7, and its Podfile names the Wirex specs repository.

## 0.3.16

- Version aligned with the other mobile SDKs. No Flutter change.

## 0.3.15

- 3-D Secure on iOS: the challenge now renders (the native view was left off-screen by the platform view's frame updates, so `state: challenge` showed an empty box).
- 3-D Secure: `dangerouslyDisableScreenProtection` in `WirexThreeDS.instance.configure()`, the same switch Reveal and Collect have. Android applies no `FLAG_SECURE` while a challenge is on screen; iOS does not cover the page while the screen is recorded or mirrored. For automated UI tests and device clouds; off by default.
- Native SDKs 0.3.15.

## 0.3.14

- Native SDKs bumped to 0.3.14: reveal now honours `dangerouslyDisableScreenProtection` for a row attached before its session binds (the window no longer stays `FLAG_SECURE` when protection was disabled), and a reveal field redacts its own debug output.

## 0.3.13

Reveal
- A row masked when the app leaves the foreground keeps your reveal request and draws again on return, as long as the session still holds the value. Past the session's 120 s lifetime the row stays masked until you load again.
- A hidden segmented field (PIN) shows the masked placeholder's glyph in every cell instead of empty boxes.
- iOS floor is 15.0 on every plugin pod.
- Android: PIN cells sized like iOS; card entry no longer leaks through a screen capture.
- Android: Reveal: PIN cells fill the row at `controlMinHeight` height in a host box of exactly that height: a blank label collapses and a field without a copy control gives the copy slot to the value.
- Reveal: new string `maskedSegmentGlyph`, drawn in every PIN cell while masked (default `*`; pass `•` for dots).

## 0.3.7

- 3-D Secure: presents the card issuer's authentication page a top-up asks for and reports the outcome.
- Wallet top-up: token mode. The checkout can execute the top-up itself and report executing / executed / failed instead of handing back a token. Standalone launch helpers build the checkout URL and parse the return link for hosts that open the checkout in a browser tab; the return link is matched at a path boundary.
- Privacy manifests ship with the iOS artifacts.
- Collect: the credential channel resolves the right pending request, times out, and no longer crashes Android on a host decline.

## 0.3.1

First public release.

- Card reveal: shows a cardholder their own card number, expiry, CVV and PIN inside the host app.
- Card collect: takes a card the user is entering and returns a token.
- Wallet top-up: hosts the Wirex checkout with Apple Pay and Google Pay.
- One environment model for every surface: `production` and `test`.
