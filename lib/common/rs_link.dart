/// A RetroShare link, retroshare://<kind>?<parameters>, as the desktop
/// writes them (RetroShareLink.cpp): its kind and its parameters.
class RsLink {
  const RsLink._(this.url, this.kind, this.params);

  /// The link as read, "&amp;" between parameters turned back into "&".
  final String url;

  /// The kind, in lower case: file, forum, identity...
  final String kind;

  final Map<String, String> params;

  /// The 16 kinds of the desktop.
  static const kinds = {
    'file',
    'extra',
    'collection',
    'certificate',
    'person',
    'identity',
    'circle',
    'forum',
    'channel',
    'posted',
    'wire',
    'chat_room',
    'search',
    'message',
    'public_msg',
    'private_chat',
  };

  /// Parameters that carry Radix64 data, where "+" is a character and not a
  /// space.
  static const _radixParams = {'groupdata', 'radix', 'gpgbase64'};

  /// The link in [text], or null when it is no RetroShare link.
  static RsLink? parse(String? text) {
    final url = (text ?? '').trim().replaceAll('&amp;', '&');
    if (!url.toLowerCase().startsWith('retroshare://')) return null;
    final rest = url.substring('retroshare://'.length);
    final question = rest.indexOf('?');
    var kind =
        (question < 0 ? rest : rest.substring(0, question)).toLowerCase();
    if (kind.endsWith('/')) kind = kind.substring(0, kind.length - 1);
    final params = <String, String>{};
    if (question >= 0) {
      for (final part in rest.substring(question + 1).split('&')) {
        if (part.isEmpty) continue;
        final equal = part.indexOf('=');
        final key = equal < 0 ? part : part.substring(0, equal);
        final raw = equal < 0 ? '' : part.substring(equal + 1);
        final name = key.toLowerCase();
        params[name] = _decode(raw, keepPlus: _radixParams.contains(name));
      }
    }
    return RsLink._(url, kind, params);
  }

  static String _decode(String raw, {required bool keepPlus}) {
    // A "%" that starts no escape is a character: written as "%25", it
    // decodes to itself.
    final text = (keepPlus ? raw : raw.replaceAll('+', ' '))
        .replaceAll(RegExp('%(?![0-9A-Fa-f]{2})'), '%25');
    try {
      return Uri.decodeComponent(text);
    } on FormatException {
      return raw;
    }
  }

  String? operator [](String key) => params[key];

  /// The name the link gives, else empty.
  String get name => params['name']?.trim() ?? '';

  /// A file link, drawn as a file with its own menu.
  bool get isFile => kind == 'file' || kind == 'extra';

  /// Old kinds the desktop no longer handles.
  bool get isObsolete => kind == 'public_msg' || kind == 'private_chat';

  /// A distant chat room: its link carries an invitation, or the 32 digits of
  /// its id (an ordinary room has "L" and 16 digits).
  bool get isDistantRoom =>
      kind == 'chat_room' &&
      (params.containsKey('invitation') ||
          RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(params['id']?.trim() ?? ''));

  /// Why the app does not open this link, or null when it does.
  String? get notInApp => switch (kind) {
        'chat_room' when isDistantRoom =>
          'This is the link of a distant chat room. The phone app has no '
              'distant chat rooms yet: open the link on your computer.',
        'file' || 'extra' || 'certificate' || 'person' || 'identity' => null,
        'forum' || 'channel' || 'chat_room' => null,
        'collection' || 'message' || 'circle' || 'posted' => null,
        'public_msg' || 'private_chat' =>
          'This is an old RetroShare link, no longer used.',
        'wire' => 'The app has no page for The Wire.',
        'search' => 'The app cannot search for files yet.',
        _ => kind.isEmpty
            ? 'This link names nothing the app knows.'
            : 'The app does not know "$kind" links.',
      };
}
