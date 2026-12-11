# wirex_mobile_sdk

Wirex card and wallet features for a Flutter app. The card values stay in native views and never
cross the Dart bridge.

- **Reveal** (`WirexReveal`, `WirexRevealFieldView`) shows cardholders their own card number, expiry,
  CVV and PIN.
- **Collect** (`WirexCollect`, `WirexCollectFormView`) takes a card the user is entering and returns
  a token in place of the card values.
- **Wallet top-up** (`WirexWalletCheckoutView`) hosts the Wirex checkout with Apple Pay and Google
  Pay.
- **Trade** (`WirexTrade`) buys and sells stocks and coins from the user's account. Your app
  supplies the bearer and signs each step in the user's wallet; the key never crosses the bridge.
- **Crypto** (`WirexCrypto`) sends stablecoins from the user's account to an address on another
  network or the same one, and gives the account's deposit addresses. It signs the same way as Trade.

Use of the SDK requires an agreement with Wirex. See [LICENSE](LICENSE).

📖 **Integration guide:** https://wirexpay.github.io/baas-mobile-flutter-sdk/ — and a runnable example in [`example/`](example/).

## Requirements

- Flutter 3.19 or later.
- iOS 15 or later; Android 6.0 (API 23) or later.

## Installation

```sh
flutter pub add wirex_mobile_sdk
```

The native SDK is installed with the package: the `WirexMobileSDK` pod on iOS,
and `com.wirexapp.baas:mobile-sdk` from Maven Central on Android, both at the package's own version.
The Android project needs `mavenCentral()` among its repositories, which Flutter templates already
include.

CocoaPods trunk is read-only since 2 December 2026, so the iOS SDK is published to the Wirex specs
repository. Add it to the app's `ios/Podfile`, above the CocoaPods CDN:

```ruby
source 'https://github.com/wirexpay/cocoapods-specs.git'
source 'https://cdn.cocoapods.org/'
```

## Environments

The SDK supports two environments, `production` and `test`, and the same two apply to every surface.
The card surfaces take `testMode`; the wallet takes the environment by name. The native SDK holds the
addresses, and no API takes a URL. An unknown name is an error: the SDK never falls back to another
environment.

The card surfaces also need the chain ID of the partner's integration, passed as `chainId` when they
are configured.

## Credentials

The SDK never issues credentials. The host implements `WirexCredentialProvider`, which returns the
user's access token, an action token for each scope the SDK asks for, and the user's email and wallet
address. The SDK asks for a token when it needs one.

`Trade` takes its own two: a `WirexTradeTokenProvider` for the bearer and a `WirexTradeSigner`. The
signer answers the owner's address and signs each 32-byte hash per EIP-191 in the user's wallet.
`Crypto` takes the same two, so one token provider and one signer serve both.

## Documentation

Every public type and member is documented in the package's API reference on pub.dev.
