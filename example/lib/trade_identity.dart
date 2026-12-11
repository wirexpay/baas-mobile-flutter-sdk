/// Who the Trade and Crypto screens act as, from the Config screen. The owner key signs. With no key, a pasted
/// bearer reads as its owner. The chain is the Config screen's, else the bearer's. The same rules as the iOS,
/// Android and React Native examples.
library;

import 'dart:convert';

import 'package:wirex_mobile_sdk/wirex_mobile_sdk.dart' show WirexTradeSigner;

import 'test_signer.dart';

const String zeroAddress = '0x0000000000000000000000000000000000000000';
const String readOnlyLine = 'read-only: the set-up, a trade and a send need ownerKey on the Config screen';

/// What a pasted bearer says about its user. The example reads the token's payload for convenience only.
/// The server checks the token, and the example never shows or logs the token itself.
class BearerClaims {
  const BearerClaims({this.owner, this.account, this.chainId, this.companyId, this.expiresAt});

  final String? owner;
  final String? account;
  final String? chainId;
  final String? companyId;

  /// Unix seconds.
  final int? expiresAt;

  static final RegExp _address = RegExp(r'^0x[0-9a-fA-F]{40}$');
  static final RegExp _digits = RegExp(r'^[0-9]+$');

  /// The claims of a JWT's payload, or null when [bearer] is not a JWT with a JSON payload.
  static BearerClaims? of(String bearer) {
    final List<String> parts = bearer.split('.');
    if (parts.length != 3) return null;
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1])), allowMalformed: true));
    } on FormatException {
      return null;
    }
    if (json is! Map<String, Object?>) return null;
    final Map<String, Object?> fields = json;
    String? text(String key) {
      final Object? value = fields[key];
      if (value is String && value.isNotEmpty) return value;
      if (value is num) return value.toString();
      return null;
    }

    final String? owner = text('user_address');
    final String? account = text('user_account_address');
    final String? chainId = text('chain_id');
    final Object? exp = fields['exp'];
    return BearerClaims(
      owner: owner != null && _address.hasMatch(owner) ? owner : null,
      account: account != null && _address.hasMatch(account) ? account : null,
      chainId: chainId != null && _digits.hasMatch(chainId) ? chainId : null,
      companyId: text('company_id'),
      expiresAt: exp is int && exp > 0 ? exp : null,
    );
  }
}

/// The signer of a session with a bearer and no key. It has the bearer owner's address, so the SDK's reads
/// find that user's accounts. It refuses to sign: the set-up, a trade and a send need the owner key.
class ReadOnlySigner implements WirexTradeSigner {
  const ReadOnlySigner(this.address);

  @override
  final String address;

  @override
  Future<String> signPersonal(String hash) => Future<String>.error(StateError(readOnlyLine));
}

/// The SDK's signer, over the example's test key. FOR TESTING ONLY, as `test_signer.dart` says.
class ExampleTradeSigner implements WirexTradeSigner {
  ExampleTradeSigner(this._signer);

  final TestSigner _signer;

  @override
  String get address => _signer.address;

  @override
  Future<String> signPersonal(String hash) async => hexOf(_signer.signPersonalHash(hexToBytes(hash)));
}

class TradeIdentity {
  const TradeIdentity({
    required this.signer,
    required this.readOnly,
    required this.chainId,
    required this.claims,
    required this.bearerPasted,
    this.problem,
  });

  /// Null when the config has no usable key and no bearer.
  final WirexTradeSigner? signer;
  final bool readOnly;
  final String chainId;
  final BearerClaims? claims;
  final bool bearerPasted;

  /// Why there is no signer, or null. Names fields, never values.
  final String? problem;

  /// The identity of the Config screen's values, read through [credential].
  static TradeIdentity from(String Function(String key) credential) {
    final String bearer = credential('bearer').trim();
    final String keyText = credential('ownerKey').trim();
    final BearerClaims? claims = bearer.isEmpty ? null : BearerClaims.of(bearer);
    final String typed = credential('chainId').trim();
    final String chainId = typed.isNotEmpty ? typed : (claims?.chainId ?? '');
    if (keyText.isNotEmpty) {
      try {
        return TradeIdentity(
          signer: ExampleTradeSigner(TestSigner.fromHex(keyText)),
          readOnly: false,
          chainId: chainId,
          claims: claims,
          bearerPasted: bearer.isNotEmpty,
        );
      } on FormatException catch (error) {
        return TradeIdentity(
            signer: null, readOnly: false, chainId: chainId, claims: claims, bearerPasted: bearer.isNotEmpty, problem: error.message);
      }
    }
    if (bearer.isNotEmpty) {
      return TradeIdentity(
        signer: ReadOnlySigner(claims?.owner ?? zeroAddress),
        readOnly: true,
        chainId: chainId,
        claims: claims,
        bearerPasted: true,
      );
    }
    return TradeIdentity(signer: null, readOnly: false, chainId: chainId, claims: null, bearerPasted: false, problem: 'ownerKey or a bearer');
  }

  /// The status lines: who signs or reads, and the pasted bearer. An address shows; a key or a token never does.
  List<String> summary({int? nowSeconds}) {
    final int now = nowSeconds ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final WirexTradeSigner? who = signer;
    final List<String> lines = <String>[
      if (who != null) '${readOnly ? 'read-only as' : 'signs as'} ${who.address}',
    ];
    if (!bearerPasted) return <String>[...lines, 'bearer from the login with ownerKey'];
    final BearerClaims? pasted = claims;
    if (pasted == null) return <String>[...lines, 'bearer pasted; it is not a JWT, so the example reads nothing from it'];
    final int? expiresAt = pasted.expiresAt;
    if (expiresAt == null) {
      lines.add('bearer pasted');
    } else {
      final int minutes = (expiresAt - now) ~/ 60;
      lines.add(minutes > 0
          ? 'bearer pasted · expires in ${minutes ~/ 60} h ${minutes % 60} min'
          : 'bearer pasted · EXPIRED: paste a new one');
    }
    final String? owner = pasted.owner;
    if (owner != null && who != null && owner.toLowerCase() != who.address.toLowerCase()) {
      lines.add("the key is not this bearer's owner ($owner): a trade fails with signer_mismatch");
    }
    final String? bearerChain = pasted.chainId;
    if (bearerChain != null && bearerChain != chainId) lines.add('the bearer is for chain $bearerChain, not $chainId');
    return lines;
  }
}

/// A holdings bar: the name and the value in cents, or null when the SDK gives none.
class HoldingsBar {
  const HoldingsBar(this.name, this.cents);

  final String name;
  final BigInt? cents;
}

/// The bars of an account: each holding, largest first, then the cash. A holding without a value goes last.
/// What the chart says when it has no bar to draw, or null when it has one. A holding with no USD value from the SDK
/// draws no bar, so "no holdings" would be wrong while the account holds a stock.
String? holdingsNote(List<HoldingsBar> bars) {
  if (bars.any((HoldingsBar bar) => bar.cents != null && bar.cents! > BigInt.zero)) return null;
  final int held = bars.where((HoldingsBar bar) => bar.name != 'cash').length;
  if (held == 0) return 'no holdings and no cash yet';
  return held == 1
      ? 'no USD value for the holding: the SDK gives none for it'
      : 'no USD value for the $held holdings: the SDK gives none for them';
}

/// A holding's `valueCents` as cents. The SDK gives the USD value to the cent as decimal text, "182.72", whatever the
/// name says; anything else is null.
BigInt? usdCents(String? text) {
  final RegExpMatch? match = text == null ? null : RegExp(r'^(\d+)(?:\.(\d{1,2}))?$').firstMatch(text);
  if (match == null) return null;
  return BigInt.parse(match.group(1)!) * BigInt.from(100) + BigInt.parse((match.group(2) ?? '').padRight(2, '0'));
}

List<HoldingsBar> holdingsBars(List<({String symbol, String? valueCents})> holdings, ({String units, int decimals})? cash) {
  final RegExp digits = RegExp(r'^[0-9]+$');
  final List<HoldingsBar> held = <HoldingsBar>[
    for (final ({String symbol, String? valueCents}) holding in holdings) HoldingsBar(holding.symbol, usdCents(holding.valueCents)),
  ]..sort((HoldingsBar a, HoldingsBar b) => (b.cents ?? BigInt.from(-1)).compareTo(a.cents ?? BigInt.from(-1)));
  BigInt? cashCents;
  if (cash != null && digits.hasMatch(cash.units) && cash.decimals >= 0) {
    final BigInt units = BigInt.parse(cash.units);
    cashCents = cash.decimals >= 2
        ? units ~/ BigInt.from(10).pow(cash.decimals - 2)
        : units * BigInt.from(10).pow(2 - cash.decimals);
  }
  return <HoldingsBar>[...held, HoldingsBar('cash', cashCents)];
}

/// Cents as `12.34 USD`, or a dash.
String showUsd(BigInt? cents) {
  if (cents == null) return '— USD';
  final BigInt hundred = BigInt.from(100);
  return '${cents ~/ hundred}.${(cents % hundred).toString().padLeft(2, '0')} USD';
}
