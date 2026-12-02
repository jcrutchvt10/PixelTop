import 'package:androidex_host/src/app_prefs_service.dart';
import 'package:androidex_host/src/companion_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AppPrefsService', () {
    test('launch mode defaults to ask and remembers explicit choices', () async {
      final prefs = AppPrefsService.instance;
      await prefs.init();
      const pkg = 'com.example.prefs.test';
      expect(prefs.launchMode(pkg), AppPrefsService.launchAsk);
      expect(prefs.quitOnClose(pkg), isFalse);

      await prefs.setLaunchMode(pkg, AppPrefsService.launchInstance);
      expect(prefs.launchMode(pkg), AppPrefsService.launchInstance);
      await prefs.setLaunchMode(pkg, AppPrefsService.launchMove);
      expect(prefs.launchMode(pkg), AppPrefsService.launchMove);
      await prefs.setQuitOnClose(pkg, true);
      expect(prefs.quitOnClose(pkg), isTrue);

      await prefs.clear(pkg);
      expect(prefs.launchMode(pkg), AppPrefsService.launchAsk);
      expect(prefs.quitOnClose(pkg), isFalse);
    });
  });

  group('CompanionState replyable notifications', () {
    test('marks notifications carrying a RemoteInput action', () {
      final state = CompanionState();
      state.updateFromMessage({
        'type': 'notification',
        'key': 'k1',
        'package': 'com.example.chat',
        'id': 1,
        'title': 'Alice',
        'text': 'lunch?',
        'replyable': true,
      });
      state.updateFromMessage({
        'type': 'notification',
        'key': 'k2',
        'package': 'com.example.mail',
        'id': 2,
        'title': 'Digest',
        'text': '',
      });
      final chat = state.notifications.firstWhere((n) => n.key == 'k1');
      final mail = state.notifications.firstWhere((n) => n.key == 'k2');
      expect(chat.replyable, isTrue);
      expect(mail.replyable, isFalse);
    });
  });
}
