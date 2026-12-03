import 'package:app_links/app_links.dart';

import '../state/granite_lake_models.dart';
import 'trade3_api_service.dart';

/// The payment schedule named by a `/tx/{txId}/ps/{psId}` link.
typedef Trade3LinkTarget = ({String transactionId, String paymentScheduleId});

/// Intake for `granite.trade3.io` pairing and payment schedule deep links
/// (design/mobile_integration.md §3).
///
/// The deep-link manager redirects QR/link taps to the app via an Android App
/// Link; this service turns those URIs into pairing codes for EP-01. Codes
/// can also be typed manually on the pairing screen when the link fails to
/// open the app.
class Trade3DeepLinkService {
  Trade3DeepLinkService({AppLinks? appLinks})
    : _appLinks = appLinks ?? AppLinks();

  static const String pairingLinkHost = 'granite.trade3.io';

  final AppLinks _appLinks;

  /// Extracts the pairing code from a deep-link URI.
  ///
  /// Accepts any path on [pairingLinkHost] — the design docs show both
  /// `/?code=…` and `/pair?code=…` — but nothing but https.
  static String? extractPairingCode(Uri uri) {
    if (uri.scheme != 'https' || uri.host.toLowerCase() != pairingLinkHost) {
      return null;
    }
    final code = uri.queryParameters['code']?.trim() ?? '';
    return code.isEmpty ? null : code;
  }

  /// Extracts the payment schedule from a `/tx/{txId}/ps/{psId}` link.
  static Trade3LinkTarget? extractTarget(Uri uri) {
    if (uri.scheme != 'https' || uri.host.toLowerCase() != pairingLinkHost) {
      return null;
    }
    final segments = uri.pathSegments;
    if (segments.length != 4 || segments[0] != 'tx' || segments[2] != 'ps') {
      return null;
    }
    final transactionId = segments[1].trim();
    final paymentScheduleId = segments[3].trim();
    if (transactionId.isEmpty || paymentScheduleId.isEmpty) {
      return null;
    }
    return (transactionId: transactionId, paymentScheduleId: paymentScheduleId);
  }

  /// Finds the linked schedule in the user's hierarchy, which also supplies
  /// the master contract and titles the link doesn't carry.
  static Trade3TargetSelection? resolveTarget(
    List<Trade3MasterContract> hierarchy,
    Trade3LinkTarget link,
  ) {
    for (final contract in hierarchy) {
      for (final transaction in contract.transactions) {
        if (transaction.id != link.transactionId) {
          continue;
        }
        for (final schedule in transaction.paymentSchedules) {
          if (schedule.id != link.paymentScheduleId) {
            continue;
          }
          return Trade3TargetSelection(
            masterContractId: contract.id,
            masterContractTitle: contract.title,
            transactionId: transaction.id,
            transactionTitle: transaction.title,
            paymentScheduleId: schedule.id,
            paymentScheduleTitle: schedule.title,
          );
        }
      }
    }
    return null;
  }

  /// The payment schedule link that launched the app (cold start), if any.
  Future<Trade3LinkTarget?> initialTarget() async {
    final Uri? uri;
    try {
      uri = await _appLinks.getInitialLink();
    } catch (_) {
      return null;
    }
    return uri == null ? null : extractTarget(uri);
  }

  /// Payment schedule links that arrive while the app is running.
  Stream<Trade3LinkTarget> targetStream() {
    return _appLinks.uriLinkStream
        .map(extractTarget)
        .where((target) => target != null)
        .cast<Trade3LinkTarget>();
  }

  /// The pairing code that launched the app (cold start), if any.
  Future<String?> initialPairingCode() async {
    final Uri? uri;
    try {
      uri = await _appLinks.getInitialLink();
    } catch (_) {
      return null;
    }
    return uri == null ? null : extractPairingCode(uri);
  }

  /// Pairing codes from links that arrive while the app is running.
  Stream<String> pairingCodeStream() {
    return _appLinks.uriLinkStream
        .map(extractPairingCode)
        .where((code) => code != null)
        .cast<String>();
  }
}
