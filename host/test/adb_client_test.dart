import 'package:androidex_host/src/adb_client.dart';
import 'package:flutter_test/flutter_test.dart';

/// `adb mdns services` and adb's exit-code-zero failure text are the two places
/// where wireless pairing silently breaks: the listing format has changed
/// between platform-tools releases, and adb reports `Failed to pair: ...` on
/// **stdout** while still exiting 0. Both are pinned here so a regression shows
/// up as a test failure rather than as "pairing does nothing" in the UI.
void main() {
  group('parseMdnsServices', () {
    test('parses the tab-separated listing of adb 34+', () {
      const output = 'List of discovered mdns services\n'
          'adb-R5CT30XXXXX-AbCdEf\t_adb-tls-pairing._tcp\t192.168.1.42:41234\n'
          'adb-R5CT30XXXXX-AbCdEf\t_adb-tls-connect._tcp\t192.168.1.42:37099\n';

      final services = AdbClient.parseMdnsServices(output);

      expect(services, hasLength(2));
      expect(services[0].type, '_adb-tls-pairing._tcp');
      expect(services[0].host, '192.168.1.42');
      expect(services[0].port, 41234);
      expect(services[0].isPairing, isTrue);
      expect(services[0].isConnect, isFalse);

      expect(services[1].type, '_adb-tls-connect._tcp');
      expect(services[1].port, 37099);
      expect(services[1].isConnect, isTrue);
      expect(services[1].isPairing, isFalse);
    });

    test('parses the space-padded listing older platform-tools prints', () {
      const output = 'List of discovered mdns services\n'
          'adb-phone    _adb-tls-connect._tcp    10.0.0.7:5555\n';

      final services = AdbClient.parseMdnsServices(output);

      expect(services, hasLength(1));
      expect(services.single.hostPort, '10.0.0.7:5555');
      expect(services.single.host, '10.0.0.7');
      expect(services.single.port, 5555);
    });

    test('skips the header, blank lines and lines without host:port', () {
      const output = '\n'
          'List of discovered mdns services\n'
          '\n'
          'adb-phone\t_adb-tls-connect._tcp\n'
          'adb-phone\t_adb-tls-connect._tcp\t10.0.0.7\n'
          'adb-phone\t_adb-tls-connect._tcp\t10.0.0.7:5555\n';

      final services = AdbClient.parseMdnsServices(output);

      expect(services, hasLength(1));
      expect(services.single.hostPort, '10.0.0.7:5555');
    });

    test('returns nothing for an empty listing', () {
      expect(AdbClient.parseMdnsServices(''), isEmpty);
      expect(AdbClient.parseMdnsServices('List of discovered mdns services\n'), isEmpty);
    });

    test('an unparsable port leaves port null instead of throwing', () {
      const service = MdnsService(
        name: 'adb-phone',
        type: '_adb-tls-connect._tcp',
        hostPort: '10.0.0.7:not-a-port',
      );

      expect(service.host, '10.0.0.7');
      expect(service.port, isNull);
    });
  });

  group('refusalMessage', () {
    test('a successful reply is not a refusal', () {
      expect(AdbClient.refusalMessage('connected to 192.168.1.42:37099'), isNull);
      expect(
        AdbClient.refusalMessage('Successfully paired to 192.168.1.42:41234'),
        isNull,
      );
      expect(AdbClient.refusalMessage(''), isNull);
    });

    test('adb failure text on stdout is reported, trimmed', () {
      // adb pair exits 0 even when pairing fails, so these must be detected
      // from the text or the UI shows a false success.
      expect(
        AdbClient.refusalMessage('Failed to pair: wrong password\n'),
        'Failed to pair: wrong password',
      );
      expect(
        AdbClient.refusalMessage('  cannot connect to 10.0.0.7:5555: Connection refused  '),
        'cannot connect to 10.0.0.7:5555: Connection refused',
      );
      expect(AdbClient.refusalMessage('error: protocol fault'), 'error: protocol fault');
      expect(AdbClient.refusalMessage('unable to connect'), 'unable to connect');
      expect(AdbClient.refusalMessage('device not found'), 'device not found');
    });

    test('matching is case-insensitive', () {
      expect(AdbClient.refusalMessage('FAILED'), 'FAILED');
      expect(AdbClient.refusalMessage('Error: nope'), 'Error: nope');
    });
  });
}
