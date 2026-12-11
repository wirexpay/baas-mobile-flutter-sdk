/// Everything the example needs at runtime that a rebuild would otherwise be required to change.
///
/// Filled on the Config screen and from a seed link. **Merge, not replace**: a key absent from a
/// pasted document keeps its previous value, so when one credential
/// expires you paste a document containing only that one. That is the whole reason this exists —
/// `action_token` lives 300 seconds, and rebuilding for each is not a workflow.
///
/// SECURITY: in memory only. Nothing here reaches shared preferences, a file or the keychain — the
/// SDK makes that promise about card values, and an example that persisted a bearer would teach the
/// opposite. Values die with the process.
///
/// The same keys every platform's example holds.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:wirex_mobile_sdk/wirex_mobile_sdk.dart';

import 'diag_log.dart';

/// Outcome of merging a pasted document.
sealed class ConfigOutcome {
  const ConfigOutcome();
}

class ConfigMerged extends ConfigOutcome {
  const ConfigMerged(this.summary);
  final String summary;
}

class ConfigRejected extends ConfigOutcome {
  const ConfigRejected(this.reason);
  final String reason;
}

/// What [LiveConfig.applySeedLinkDetailed] did: the KEY NAMES it set, or why it set nothing. Safe to
/// show and to log — no value travels in it.
class SeedLinkOutcome {
  const SeedLinkOutcome.applied(this.keys, {this.skipped = const <String>[]}) : reason = null;
  const SeedLinkOutcome.rejected(String this.reason)
      : keys = const <String>[],
        skipped = const <String>[];

  /// Names of the keys set, in payload order. Empty when rejected.
  final List<String> keys;

  /// Keys left alone because the Config screen set them, which wins over a link.
  final List<String> skipped;

  /// Why nothing was applied; null when [keys] were.
  final String? reason;

  bool get isApplied => reason == null;

  /// The count, or null when rejected — what [LiveConfig.applySeedLink] returns.
  int? get applied => isApplied ? keys.length : null;
}

/// Which look the example shows. The EXAMPLE's own policy, not the SDK's: `system` is resolved here
/// and the map that wins is handed over, because only a host knows what dark means to its own design
/// system.
/// Shared runtime state for every screen in this example.
///
/// A `ChangeNotifier` because appearance belongs to a SCREEN OF ITS OWN and applies to BOTH surfaces.
/// This is the Flutter equivalent of the notification the native examples post.
class LiveConfig extends ChangeNotifier {
  LiveConfig._();

  static final LiveConfig instance = LiveConfig._();

  static const List<String> _known = <String>[
    'environment', 'bearer', 'email', 'wallet', 'cardId', 'actionToken', 'cardholderName', 'chainId', 'baasApiUrl',
    // Screen-capture protection (`FLAG_SECURE`). Only `'true'` disables it; unset / anything else keeps
    // it ON — the secure default. Set it from the Config screen or the seed deep link to capture the
    // reveal / collect surfaces in a test.
    'disableScreenProtection',
    // Per-surface inputs a seed link may carry, so a test device needs no typing at all: the 3DS screen's
    // orchestrator URL and the Checkout screen's checkout token / estimation id / provider.
    'threeDsUrl', 'checkoutToken', 'estimationId', 'walletProvider',
    // The Trade screen. `ownerKey` is a test user's private key: memory only, never in a seed link.
    'companyId', 'ownerKey',
  ];

  /// Whether to pass `dangerouslyDisableScreenProtection: true` to the SDK. Default false (protection
  /// ON — the secure default); set `disableScreenProtection=true` to screenshot the surfaces in a test.
  bool get disableScreenProtection => credential('disableScreenProtection') == 'true';

  /// Bumped whenever a credential / identity value changes, so a screen can rebuild. Separate from
  /// the `ChangeNotifier` this class uses for appearance: a credential change may have to rebuild a
  /// session or reconfigure a surface, an appearance change must never do either.
  final ValueNotifier<int> credentialsRevision = ValueNotifier<int>(0);

  final Map<String, String> _credentials = <String, String>{};

  /// The example keeps one map per mode and hands over the one that matches.
  final Map<String, Object?> _lightTokens = <String, Object?>{};
  final Map<String, Object?> _darkTokens = <String, Object?>{};

  /// Keys the Config screen set this run; a later seed link leaves them alone.
  final Set<String> _tabKeys = <String>{};

  String credential(String key) => _credentials[key] ?? '';

  /// Writes a single key — the per-field Config screen's edit. An EMPTY value CLEARS the key, matching
  /// [applyCredentials]. `notify` is false while a field is mid-edit (every keystroke) and true when
  /// it loses focus, so a screen rebuilds once on blur rather than on every character.
  void setCredential(String key, String value, {bool notify = true}) {
    _write(key, value);
    if (value.isEmpty) {
      _tabKeys.remove(key);
    } else {
      _tabKeys.add(key);
    }
    if (!notify) return;
    // Logged on commit only (blur / switch / chip), never per keystroke — and never the value.
    DiagLog.instance.config(switch (key) {
      'environment' => 'environment switched to ${value.isEmpty ? 'test' : value}',
      'disableScreenProtection' => 'screen-capture protection ${value == 'true' ? 'OFF' : 'ON'}',
      _ => value.isEmpty ? 'cleared $key' : 'set $key = ${shownConfigValue(key, value)}',
    });
    credentialsRevision.value++;
  }

  /// The SDK environment NAME the Config screen selected, defaulting to `test`. A name, never a URL.
  String get environment {
    final value = credential('environment');
    return value.isEmpty ? 'test' : value;
  }

  /// `test` everywhere but the production name — mirrors `exampleConfig.ts`.
  bool get isTestMode => environment != 'production';

  /// The native / RN examples name identity `userWallet` / `userEmail`; one seed link serves every
  /// platform.
  static const Map<String, String> _seedAliases = <String, String>{'userWallet': 'wallet', 'userEmail': 'email'};

  /// Applies a `wirexqa://seed?d=<base64url(JSON)>` link — the deep link the example registers — from
  /// the launch URI or from text pasted into the Config screen. Returns how many values were set, or null
  /// when [uri] is not a seed link (other scheme or host, no `d`, undecodable); [applySeedLinkDetailed]
  /// says which. Any key but `ownerKey` is applied, the bearer included; the payload is one base64
  /// param (no `&`/`+` to mangle). A real integration mints these from its own auth and the user's
  /// wallet; this only saves typing on a test device — every value stays in memory only.
  int? applySeedLink(Uri? uri) => applySeedLinkDetailed(uri).applied;

  /// The schemes this example answers to: `wirexqa-flutter://` is its own (iOS opens ONE app per
  /// scheme, so each example has one); `wirexqa://` is the shared one every example also registers.
  static const List<String> seedSchemes = <String>['wirexqa', 'wirexqa-flutter'];

  /// [applySeedLink] with the reason for a refusal and the names of the keys it set. Nothing it
  /// returns carries a value.
  SeedLinkOutcome applySeedLinkDetailed(Uri? uri) {
    if (uri == null) return const SeedLinkOutcome.rejected('not a URL');
    if (!seedSchemes.contains(uri.scheme)) {
      return SeedLinkOutcome.rejected(
          "scheme '${uri.scheme}' is not accepted by this example (accepts: ${seedSchemes.join(', ')})");
    }
    if (uri.host != 'seed') return SeedLinkOutcome.rejected("host is '${uri.host}', expected seed");
    final String? d = uri.queryParameters['d'];
    if (d == null || d.isEmpty) return const SeedLinkOutcome.rejected('no d= parameter');
    final String decoded;
    try {
      decoded = utf8.decode(base64Url.decode(base64Url.normalize(d)));
    } catch (_) {
      return const SeedLinkOutcome.rejected('base64 decode failed');
    }
    final Map<String, dynamic> json;
    try {
      json = jsonDecode(decoded) as Map<String, dynamic>;
    } catch (e) {
      // SECURITY: never the parser's message — it quotes the decoded payload, bearer included.
      return SeedLinkOutcome.rejected(
          'JSON parse failed: the link looks cut short (${uri.toString().length} chars, ${decoded.length} decoded) — copy the whole link again');
    }
    // SECURITY: links travel in chats and QR codes, and a key never expires as a bearer does.
    if (json.containsKey('ownerKey')) {
      return const SeedLinkOutcome.rejected('a seed link never carries ownerKey: set it on the Config screen');
    }
    final List<String> keys = <String>[];
    final List<String> skipped = <String>[];
    json.forEach((String rawKey, dynamic value) {
      if (value == null || '$value'.isEmpty) return;
      final String key = _seedAliases[rawKey] ?? rawKey;
      if (_tabKeys.contains(key)) {
        skipped.add(key);
        return;
      }
      _write(key, '$value');
      keys.add(key);
    });
    credentialsRevision.value++;
    return SeedLinkOutcome.applied(keys, skipped: skipped);
  }

  /// [applySeedLink] for text pasted into the Config screen.
  int? applySeedLinkText(String text) => applySeedLinkTextDetailed(text).applied;

  /// [applySeedLinkDetailed] for text pasted into the Config screen.
  SeedLinkOutcome applySeedLinkTextDetailed(String text) => applySeedLinkDetailed(Uri.tryParse(text.trim()));

  /// Clears every credential / identity value back to empty (environment falls back to `test`).
  void resetCredentials() {
    _credentials.clear();
    _tabKeys.clear();
    DiagLog.instance.config('reset all');
    credentialsRevision.value++;
  }

  ConfigOutcome applyCredentials(String json) {
    final parsed = _parse(json);
    if (parsed == null) return const ConfigRejected('not valid JSON');

    final applied = <String>[];
    final cleared = <String>[];
    final unknown = <String>[];
    parsed.forEach((key, value) {
      if (!_known.contains(key)) {
        unknown.add(key);
        return;
      }
      if (value is! String) return;
      // An EMPTY string clears the key — see LiveConfig.swift for why this is not the same as
      // omitting it.
      if (value.isEmpty) {
        _credentials.remove(key);
        _tabKeys.remove(key);
        cleared.add(key);
        return;
      }
      _credentials[key] = value;
      _tabKeys.add(key);
      applied.add(key);
    });

    if (applied.isEmpty && cleared.isEmpty && unknown.isEmpty) {
      return const ConfigRejected('no recognised keys');
    }
    var summary = 'merged: ${(applied..sort()).join(', ')}';
    DiagLog.instance.config('pasted JSON: $summary');
    if (cleared.isNotEmpty) summary += ' · CLEARED: ${(cleared..sort()).join(', ')}';
    // Named rather than ignored: a typo in a key would otherwise look like a successful paste.
    if (unknown.isNotEmpty) summary += ' · IGNORED unknown: ${(unknown..sort()).join(', ')}';
    return ConfigMerged(summary);
  }

  /// Per-key presence, and for JWTs whether they are still valid. The expiry check is the point: an
  /// expired `action_token` and a missing one fail identically at the API, and knowing which is the
  /// difference between pasting a new token and hunting a bug.
  String credentialsStatus() => <String>[
        'bearer', 'actionToken', 'cardId', 'cardholderName', 'email', 'wallet', 'companyId', 'ownerKey',
      ]
      .map((key) {
        final value = credential(key);
        if (value.isEmpty) return '$key: —';
        final expiry = _jwtExpirySeconds(value);
        if (expiry == null) return '$key: set';
        final remaining = expiry - DateTime.now().millisecondsSinceEpoch ~/ 1000;
        return remaining > 0 ? '$key: valid ${remaining}s' : '$key: EXPIRED ${-remaining}s ago';
      })
      .join('\n');

  /// Which look the example is showing, shared by both surfaces.
  ///
  /// `system` is the EXAMPLE's own policy, not the SDK's — it is resolved here against the platform
  /// brightness, and the SDK is handed the map that won together with the mode it IS.
  /// Whether the DEVICE is dark. Nothing else decides.
  ///
  /// The example used to carry its own `light | dark | system` choice, with a segmented control on
  /// the Appearance screen and a second editor for dark-only tokens. That put a theme vocabulary on
  /// screen the SDK does not have: it resolves no theme and holds no palette — it draws the one
  /// complete document it is handed. A control the SDK cannot honour teaches a partner the wrong
  /// contract, so the OS decides and the example swaps the document.
  bool isDarkMode(bool osIsDark) => osIsDark;

  /// The token maps as the collect binding takes them — raw, because its native reader parses the
  /// document rather than a Dart-side type. Reveal takes the typed form; both come from one source.
  ///
  /// A SNAPSHOT whose identity changes exactly when the tokens do — not on every read, and not never.
  /// Returning `Map.unmodifiable` per call makes every rebuild look like a change, so the collect form
  /// takes an `update` per keystroke; returning the mutable map itself makes no rebuild look like a
  /// change, so a preset does not reach the form until something else rebuilds it. A widget comparing
  /// `widget.appearance != oldWidget.appearance` needs identity to mean something.
  /// The map for the mode being shown, as the collect binding takes it.
  Map<String, Object?> appearanceTokens(bool osIsDark) =>
      isDarkMode(osIsDark) ? _darkSnapshot : _lightSnapshot;

  /// The raw maps, for the editor that edits them.
  Map<String, Object?> get lightTokens => _lightSnapshot;
  Map<String, Object?> get darkTokens => _darkSnapshot;

  Map<String, Object?> _lightSnapshot = const <String, Object?>{};
  Map<String, Object?> _darkSnapshot = const <String, Object?>{};

  void _publishAppearance() {
    _lightSnapshot = Map<String, Object?>.unmodifiable(_lightTokens);
    _darkSnapshot = Map<String, Object?>.unmodifiable(_darkTokens);
    notifyListeners();
  }

  /// Replaces both maps outright. What a preset button does — a merge would leave the last one on.
  void setAppearance(Map<String, Object?> light, Map<String, Object?> dark) {
    DiagLog.instance.config('appearance replaced: light ${light.length} tokens, dark ${dark.length} tokens');
    _lightTokens
      ..clear()
      ..addAll(light);
    _darkTokens
      ..clear()
      ..addAll(dark);
    _publishAppearance();
  }

  /// Merges into the document currently on screen — the one the editor is showing.
  ///
  /// One applier, not a light one and a dark one. The second editor described a layering the SDK
  /// never does: it is handed one complete document and draws it.
  ConfigOutcome applyAppearance(String json, bool osIsDark) {
    final parsed = _parse(json);
    if (parsed == null) return const ConfigRejected('not valid JSON');
    DiagLog.instance.config('appearance merged (${isDarkMode(osIsDark) ? 'dark' : 'light'}): ${(parsed.keys.toList()..sort()).join(', ')}');
    if (isDarkMode(osIsDark)) {
      _darkTokens.addAll(parsed);
    } else {
      _lightTokens.addAll(parsed);
    }
    _publishAppearance();
    return ConfigMerged('merged: ${(parsed.keys.toList()..sort()).join(', ')}');
  }

  void resetAppearance() {
    DiagLog.instance.config('appearance reset');
    _lightTokens.clear();
    _darkTokens.clear();
    _publishAppearance();
  }

  /// The tokens for the mode being shown, named exactly as `contract/appearance.tokens.json` names them.
  /// Unset tokens are simply absent, so the SDK applies that mode's own default rather than
  /// something reimplemented here.
  WirexRevealAppearance appearance(bool osIsDark) => _appearanceFrom(
      isDarkMode(osIsDark) ? _darkTokens : _lightTokens);

  WirexRevealAppearance _appearanceFrom(Map<String, Object?> tokens) {
    String? text(String key) => tokens[key] as String?;
    double? number(String key) => (tokens[key] as num?)?.toDouble();

    return WirexRevealAppearance(
      colorText: text('colorText'),
      colorLabel: text('colorLabel'),
      colorPlaceholder: text('colorPlaceholder'),
      colorError: text('colorError'),
      colorFocus: text('colorFocus'),
      colorBackground: text('colorBackground'),
      colorBorder: text('colorBorder'),
      surfaceColor: text('surfaceColor'),
      fontFamily: text('fontFamily'),
      fontSizeBase: number('fontSizeBase'),
      fontSizeLabel: number('fontSizeLabel'),
      lineHeightBase: number('lineHeightBase'),
      lineHeightLabel: number('lineHeightLabel'),
      fontWeightBase: text('fontWeightBase'),
      fontWeightLabel: text('fontWeightLabel'),
      textAlignBase: text('textAlignBase'),
      textAlignLabel: text('textAlignLabel'),
      borderRadius: number('borderRadius'),
      borderWidth: number('borderWidth'),
      spacingUnit: number('spacingUnit'),
      paddingHorizontal: number('paddingHorizontal'),
      paddingVertical: number('paddingVertical'),
      paddingValueHorizontal: number('paddingValueHorizontal'),
      paddingValueVertical: number('paddingValueVertical'),
      spacingLabel: number('spacingLabel'),
      spacingAction: number('spacingAction'),
      iconSize: number('iconSize'),
      controlMinHeight: number('controlMinHeight'),
    );
  }

  void _write(String key, String value) {
    if (value.isEmpty) {
      _credentials.remove(key);
    } else {
      _credentials[key] = value;
    }
  }

  Map<String, Object?>? _parse(String json) {
    final trimmed = json.trim();
    if (trimmed.isEmpty) return null;
    try {
      final decoded = jsonDecode(trimmed);
      return decoded is Map<String, Object?> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// `exp` from an unverified JWT payload. The signature is NOT checked and must not be: this is a
  /// convenience for the operator, and the server is the only thing entitled to trust a token.
  int? _jwtExpirySeconds(String token) {
    final segments = token.split('.');
    if (segments.length != 3) return null;
    try {
      var payload = segments[1].replaceAll('-', '+').replaceAll('_', '/');
      payload += '=' * ((4 - payload.length % 4) % 4);
      final claims = jsonDecode(utf8.decode(base64.decode(payload))) as Map<String, Object?>;
      final exp = claims['exp'];
      return exp is int ? exp : null;
    } catch (_) {
      return null;
    }
  }
}

/// What a Config value looks like in the log. A key shows its form only, a bearer its claims, any other value
/// itself with addresses and long tokens cut; spaces around a value are flagged, since they break a paste.
String shownConfigValue(String key, String value) {
  final String trimmed = value.trim();
  final String spaces = trimmed == value ? '' : ' (spaces around the value)';
  final String lower = key.toLowerCase();
  if (lower.contains('ownerkey') || lower.contains('privatekey')) {
    final bool hex = RegExp(r'^(0x)?[0-9a-fA-F]{64}$').hasMatch(trimmed);
    return '<${value.length} chars, ${hex ? '64 hex' : 'NOT 64 hex'}${trimmed.startsWith('0x') ? ', 0x' : ''}>$spaces';
  }
  if (lower.contains('bearer') || lower.contains('actiontoken')) {
    final List<String> parts = trimmed.split('.');
    if (parts.length == 3) {
      try {
        final Map<String, dynamic> claims =
            jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1])))) as Map<String, dynamic>;
        final Object? exp = claims['exp'];
        final String expires = exp is int ? DateTime.fromMillisecondsSinceEpoch(exp * 1000, isUtc: true).toIso8601String() : '?';
        return '<jwt ${value.length} chars iss=${claims['iss']} company=${claims['company_id'] ?? '-'} chain=${claims['chain_id'] ?? '-'} exp=$expires>$spaces';
      } catch (_) {}
    }
    return '<${value.length} chars, not a JWT>$spaces';
  }
  // A checkout token is a secret whatever its shape: its length only.
  if (lower.contains('checkouttoken')) return '<${value.length} chars>$spaces';
  // The 3DS URL carries the backend's session in its query: its origin only, as the 3DS screen logs it.
  if (lower.contains('threedsurl')) {
    final Uri? uri = Uri.tryParse(trimmed);
    return '${uri == null || !uri.hasScheme ? '<not a url>' : uri.origin} (${value.length} chars)$spaces';
  }
  // Personal data: its length only.
  if (lower.contains('email') || lower.contains('cardholder')) return '<${value.length} chars>$spaces';
  final String shown = trimmed
      .replaceAllMapped(RegExp(r'0x[0-9a-fA-F]{40}'), (Match m) => '${m[0]!.substring(0, 6)}…${m[0]!.substring(38)}')
      .replaceAllMapped(RegExp(r'[A-Za-z0-9+/_=-]{48,}'), (Match m) => '<token ${m[0]!.length} chars>');
  return '"$shown"$spaces';
}
