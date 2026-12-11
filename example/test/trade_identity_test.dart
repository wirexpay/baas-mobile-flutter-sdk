import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wirex_mobile_sdk_example/trade_identity.dart';

/// An unsigned JWT with [payload]. The example reads claims and never checks a signature.
String _jwt(Map<String, Object?> payload) =>
    'eyJhbGciOiJub25lIn0.${base64Url.encode(utf8.encode(jsonEncode(payload))).replaceAll('=', '')}.c2ln';

const String _addressOne = '0x7E5F4552091A69125d5DfCb7b8C2659029395Bdf';
final String _keyOne = '0x${'0' * 63}1';

void main() {
  test('reads the owner, the chain and the expiry from a bearer', () {
    final BearerClaims claims = BearerClaims.of(_jwt(<String, Object?>{
      'user_address': _addressOne,
      'user_account_address': '0x${'0' * 39}2',
      'chain_id': 8453,
      'company_id': 'c',
      'exp': 2000000000,
      'name': 'Zoë',
    }))!;
    expect(claims.owner, _addressOne);
    expect(claims.account, '0x${'0' * 39}2');
    expect(claims.chainId, '8453');
    expect(claims.companyId, 'c');
    expect(claims.expiresAt, 2000000000);
    expect(BearerClaims.of('not-a-jwt'), isNull);
    expect(BearerClaims.of(_jwt(<String, Object?>{'chain_id': '84 53'}))!.chainId, isNull);
  });

  test('reads only as the bearer owner when there is no key', () async {
    final Map<String, String> values = <String, String>{
      'bearer': _jwt(<String, Object?>{'user_address': _addressOne, 'chain_id': '8453'}),
    };
    final TradeIdentity identity = TradeIdentity.from((String key) => values[key] ?? '');
    expect(identity.readOnly, isTrue);
    expect(identity.signer!.address, _addressOne);
    expect(identity.chainId, '8453');
    await expectLater(identity.signer!.signPersonal('0x${'ab' * 32}'), throwsA(isA<StateError>()));
  });

  test('signs with the key, keeps the typed chain, and names what does not match', () {
    final Map<String, String> values = <String, String>{
      'ownerKey': _keyOne,
      'chainId': '5042',
      'bearer': _jwt(<String, Object?>{'user_address': '0x${'0' * 39}9', 'chain_id': '8453', 'exp': 1000000600}),
    };
    final TradeIdentity identity = TradeIdentity.from((String key) => values[key] ?? '');
    expect(identity.readOnly, isFalse);
    expect(identity.chainId, '5042');
    expect(identity.summary(nowSeconds: 1000000000), <String>[
      'signs as $_addressOne',
      'bearer pasted · expires in 0 h 10 min',
      "the key is not this bearer's owner (0x${'0' * 39}9): a trade fails with signer_mismatch",
      'the bearer is for chain 8453, not 5042',
    ]);
    expect(TradeIdentity.from((String key) => key == 'ownerKey' ? '0x1234' : '').signer, isNull);
    expect(TradeIdentity.from((String key) => '').problem, 'ownerKey or a bearer');
  });


  test('sorts the holdings by value and ends with the cash', () {
    final List<HoldingsBar> bars = holdingsBars(
      <({String symbol, String? valueCents})>[
        // The SDK's valueCents is USD to the cent as decimal text.
        (symbol: 'AAPL', valueCents: '12.34'),
        (symbol: 'ETH', valueCents: null),
        (symbol: 'TSLA', valueCents: '999.99'),
      ],
      (units: '2500000', decimals: 6),
    );
    expect(bars.map((HoldingsBar bar) => bar.name), <String>['TSLA', 'AAPL', 'ETH', 'cash']);
    expect(bars.map((HoldingsBar bar) => bar.cents), <BigInt?>[BigInt.from(99999), BigInt.from(1234), null, BigInt.from(250)]);
    expect(usdCents('182.72'), BigInt.from(18272));
    expect(usdCents('1.5'), BigInt.from(150));
    expect(usdCents('1.234'), isNull);
    expect(bars.last.cents, BigInt.from(250));
    expect(showUsd(BigInt.from(1234)), '12.34 USD');
    expect(showUsd(BigInt.from(5)), '0.05 USD');
    expect(showUsd(null), '— USD');
  });
}
