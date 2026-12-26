import 'package:flutter_test/flutter_test.dart';
import 'package:retroshare/common/rs_link.dart';

void main() {
  group('RsLink.parse', () {
    test('every kind of the desktop is read', () {
      for (final kind in RsLink.kinds) {
        final link = RsLink.parse('retroshare://$kind?name=x');
        expect(link?.kind, kind);
      }
    });

    test('not a RetroShare link', () {
      expect(RsLink.parse('https://example.org'), isNull);
      expect(RsLink.parse(null), isNull);
      expect(RsLink.parse(''), isNull);
    });

    test('file link: name, size, hash; percent and plus spaces', () {
      final link = RsLink.parse(
        'retroshare://file?name=My%20file+v2.apk&size=151823185&hash=fc4f86',
      )!;
      expect(link.kind, 'file');
      expect(link.isFile, isTrue);
      expect(link.name, 'My file v2.apk');
      expect(link['size'], '151823185');
      expect(link['hash'], 'fc4f86');
    });

    test('"&amp;" between parameters', () {
      final link = RsLink.parse(
        'retroshare://forum?name=Re%3A%20Names&amp;id=276634e6&amp;msgid=4c7b92',
      )!;
      expect(link.kind, 'forum');
      expect(link.name, 'Re: Names');
      expect(link['id'], '276634e6');
      expect(link['msgid'], '4c7b92');
    });

    test('Radix64 data keeps its "+"', () {
      final link = RsLink.parse(
        'retroshare://identity?gxsid=ab12&name=Bob&groupdata=AAB+cd/ef%3D%3D',
      )!;
      expect(link['groupdata'], 'AAB+cd/ef==');
      expect(link['gxsid'], 'ab12');
    });

    test('kind in upper case, trailing slash, spaces around', () {
      final link = RsLink.parse('  RetroShare://Chat_Room/?id=LABC&name=r  ')!;
      expect(link.kind, 'chat_room');
      expect(link['id'], 'LABC');
    });

    test('what the app opens, what it explains', () {
      for (final kind in [
        'file',
        'extra',
        'certificate',
        'person',
        'identity',
        'forum',
        'channel',
        'chat_room',
        'collection',
        'message',
        'circle',
        'posted',
      ]) {
        expect(RsLink.parse('retroshare://$kind?x=1')!.notInApp, isNull);
      }
      for (final kind in ['public_msg', 'private_chat']) {
        final link = RsLink.parse('retroshare://$kind?x=1')!;
        expect(link.isObsolete, isTrue);
        expect(link.notInApp, contains('old'));
      }
      for (final kind in [
        'wire',
        'search',
      ]) {
        expect(RsLink.parse('retroshare://$kind?x=1')!.notInApp, isNotNull);
      }
    });

    test('a distant chat room is told from an ordinary one', () {
      const id = 'fa08cb6bd24b2d279c566a69b7f808e3';
      for (final url in [
        'retroshare://chat_room?name=DCR1&id=$id&invitation=AAB%2Bcd%3D%3D',
        'retroshare://chat_room?name=DCR1&id=$id',
      ]) {
        final link = RsLink.parse(url)!;
        expect(link.isDistantRoom, isTrue);
        expect(link.notInApp, contains('distant chat room'));
      }
      final room =
          RsLink.parse('retroshare://chat_room?name=r&id=L0123456789ABCDEF')!;
      expect(room.isDistantRoom, isFalse);
      expect(room.notInApp, isNull);
    });

    test('a malformed percent sign does not throw', () {
      final link = RsLink.parse('retroshare://file?name=100%&hash=h')!;
      expect(link.name, '100%');
    });
  });
}
