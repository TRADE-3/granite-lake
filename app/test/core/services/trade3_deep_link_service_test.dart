import 'package:flutter_test/flutter_test.dart';
import 'package:granite_lake/core/services/trade3_api_service.dart';
import 'package:granite_lake/core/services/trade3_deep_link_service.dart';

void main() {
  group('Trade3DeepLinkService.extractPairingCode', () {
    test('extracts the code from the /?code= link shape', () {
      expect(
        Trade3DeepLinkService.extractPairingCode(
          Uri.parse('https://granite.trade3.io/?code=bc35112c-4bdb-4aab'),
        ),
        'bc35112c-4bdb-4aab',
      );
    });

    test('extracts the code from the /pair?code= link shape', () {
      expect(
        Trade3DeepLinkService.extractPairingCode(
          Uri.parse('https://granite.trade3.io/pair?code=abc123'),
        ),
        'abc123',
      );
    });

    test('trims whitespace-padded codes', () {
      expect(
        Trade3DeepLinkService.extractPairingCode(
          Uri.parse('https://granite.trade3.io/pair?code=%20abc%20'),
        ),
        'abc',
      );
    });

    test('rejects links without a code', () {
      expect(
        Trade3DeepLinkService.extractPairingCode(
          Uri.parse('https://granite.trade3.io/pair'),
        ),
        isNull,
      );
    });

    test('rejects empty codes', () {
      expect(
        Trade3DeepLinkService.extractPairingCode(
          Uri.parse('https://granite.trade3.io/?code='),
        ),
        isNull,
      );
      expect(
        Trade3DeepLinkService.extractPairingCode(
          Uri.parse('https://granite.trade3.io/?code=%20%20'),
        ),
        isNull,
      );
    });

    test('rejects other hosts', () {
      expect(
        Trade3DeepLinkService.extractPairingCode(
          Uri.parse('https://evil.example.com/pair?code=abc'),
        ),
        isNull,
      );
      // A lookalike suffix host must not match: Uri lowercases the host but
      // keeps subdomain structure, so granite.trade3.io.evil.com is rejected.
      expect(
        Trade3DeepLinkService.extractPairingCode(
          Uri.parse('https://granite.trade3.io.evil.com/pair?code=abc'),
        ),
        isNull,
      );
    });

    test('rejects non-https schemes', () {
      expect(
        Trade3DeepLinkService.extractPairingCode(
          Uri.parse('http://granite.trade3.io/?code=abc'),
        ),
        isNull,
      );
      expect(
        Trade3DeepLinkService.extractPairingCode(
          Uri.parse('granite://pair?code=abc'),
        ),
        isNull,
      );
    });
  });

  group('Trade3DeepLinkService.extractTarget', () {
    Trade3LinkTarget? parse(String url) =>
        Trade3DeepLinkService.extractTarget(Uri.parse(url));

    test('extracts the transaction and payment schedule ids', () {
      expect(parse('https://granite.trade3.io/tx/45/ps/101'), (
        transactionId: '45',
        paymentScheduleId: '101',
      ));
    });

    test('rejects other hosts, schemes and paths', () {
      for (final url in [
        'http://granite.trade3.io/tx/45/ps/101',
        'https://evil.example.com/tx/45/ps/101',
        'https://granite.trade3.io/tx/45',
        'https://granite.trade3.io/tx/45/ps/',
        'https://granite.trade3.io/tx/%20/ps/101',
        'https://granite.trade3.io/tx/45/ps/101/extra',
        'https://granite.trade3.io/ps/101/tx/45',
        'https://granite.trade3.io/pair?code=abc',
      ]) {
        expect(parse(url), isNull, reason: url);
      }
    });
  });

  group('Trade3DeepLinkService.resolveTarget', () {
    final hierarchy = Trade3MasterContract.listFromJson([
      {
        'id': 12,
        'title': 'Contract',
        'transactions': [
          {
            'id': 45,
            'title': 'Transaction',
            'payment_schedules': [
              {'id': 101, 'title': 'Schedule'},
            ],
          },
        ],
      },
    ]);

    test('fills in the master contract and titles', () {
      final target = Trade3DeepLinkService.resolveTarget(hierarchy, (
        transactionId: '45',
        paymentScheduleId: '101',
      ));
      expect(target?.projectId, 't3:12:45:101');
      expect(target?.projectTitle, 'Contract › Transaction › Schedule');
    });

    test('returns null for a schedule outside the transaction', () {
      expect(
        Trade3DeepLinkService.resolveTarget(hierarchy, (
          transactionId: '46',
          paymentScheduleId: '101',
        )),
        isNull,
      );
    });
  });
}
