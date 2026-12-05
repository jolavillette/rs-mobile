import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/provider/auth.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';

/// The marks of the messages sent in a distant chat, and the read receipts of
/// the messages received there.
///
/// The core names each distant chat message by a reference (its author and an
/// id made from its content) in ChatMessage::msg_ref, on the message it sends
/// and on the one it receives. RsChatReceiptEvent then tells, per reference,
/// that a sent message reached the other node (the tunnel acknowledged it) or
/// that its reader displayed it (only from a reader that sends read receipts).
/// The marks are not kept: a chat reloaded from the history has none.
class ChatReceipts extends ChangeNotifier with WidgetsBindingObserver {
  ChatReceipts._();

  static final ChatReceipts instance = ChatReceipts._();

  // RsChatServiceEventCode::CHAT_MESSAGE_RECEIVED.
  static const int _messageEvent = 1;
  // RsChatReceiptKind.
  static const int _delivered = 1;
  static const int _read = 2;
  // ChatMessage::chatflags of a line reloaded from the history, of a status.
  static const int _historyFlag = 0x0004;
  static const int _systemFlag = 0x0008;

  AuthToken? _authToken;
  bool _observing = false;

  /// Whether this node sends read receipts; null until the core told.
  bool? _sendReadReceipts;

  /// The reference of each message, set on arrival (received) or when its
  /// bubble is first shown (sent).
  final Expando<String> _refOf = Expando<String>();

  /// References of the messages sent, per distant chat, not given to a bubble
  /// yet: the core announces a sent message on its own, with its text.
  final Map<String, List<_SentRef>> _sent = {};

  /// Highest receipt per reference: _delivered or _read.
  final Map<String, int> _state = {};

  /// Received messages shown, per distant chat, waiting to be marked read.
  final Map<String, Map<String, Map<String, dynamic>>> _toMark = {};
  final Set<String> _marked = {};
  Timer? _markTimer;

  /// Registers the chat event handler [listenCb] as the wrapper's
  /// eventsRegisterChatMessage does, and reads the receipts on the way.
  Future<StreamSubscription<String>?> registerChatEvents({
    required void Function(dynamic json, ChatMessage? msg) listenCb,
    required AuthToken authToken,
  }) {
    _authToken = authToken;
    if (!_observing) {
      _observing = true;
      WidgetsBinding.instance.addObserver(this);
    }
    unawaited(_loadSetting());
    return RsEvents.registerEventsHandler(
      RsEventType.CHAT_MESSAGE,
      (dynamic subscription, dynamic event) {
        ChatMessage? msg;
        if (event is Map && event['mChatMessage'] is Map) {
          final json = event['mChatMessage'] as Map;
          msg = ChatMessage.fromJson(Map<String, dynamic>.from(json));
          final ref = _refKey(json['msg_ref']);
          if (ref != null) _refOf[msg] = ref;
        } else if (event is Map) {
          _readEvent(event);
        }
        listenCb(event, msg);
      },
      authToken,
      onError: null,
    );
  }

  Future<void> _loadSetting() async {
    final authToken = _authToken;
    if (authToken == null) return;
    try {
      final response = await rsApiCall(
        '/rsChats/getChatReadReceipts',
        authToken: authToken,
      );
      final retval = response['retval'];
      _sendReadReceipts = retval is bool ? retval : null;
    } catch (e) {
      debugPrint('Read receipts: could not read the setting: $e');
    }
  }

  /// Whether this node sends read receipts, as the core says; null when the
  /// core does not know of them.
  Future<bool?> getSendReadReceipts() async {
    await _loadSetting();
    return _sendReadReceipts;
  }

  Future<void> setSendReadReceipts(bool enabled) async {
    final authToken = _authToken;
    if (authToken == null) throw StateError('Not authenticated');
    await rsApiCall(
      '/rsChats/setChatReadReceipts',
      authToken: authToken,
      params: {'enabled': enabled},
    );
    _sendReadReceipts = enabled;
  }

  void _readEvent(Map<dynamic, dynamic> event) {
    // A message this node sent (RsChatServiceEvent): its reference.
    final sent = event['mMsg'];
    if (sent is Map &&
        _number(event['mEventCode']) == _messageEvent &&
        sent['incoming'] == false) {
      final chat = _distantId(sent['chat_id']);
      final ref = _refKey(sent['msg_ref']);
      if (chat == null || ref == null) return;
      final list = _sent.putIfAbsent(chat, () => <_SentRef>[])
        ..add(
          _SentRef('${sent['msg'] ?? ''}', _number(sent['sendTime']), ref),
        );
      if (list.length > 50) list.removeAt(0);
      notifyListeners();
      return;
    }

    // RsChatReceiptEvent.
    if (!event.containsKey('mKind') || event['mMsgs'] is! List) return;
    final kind = _number(event['mKind']);
    if (kind != _delivered && kind != _read) return;
    var changed = false;
    for (final m in event['mMsgs'] as List) {
      final ref = _refKey(m);
      if (ref == null) continue;
      if ((_state[ref] ?? 0) < kind) {
        _state[ref] = kind;
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  /// The mark of the message [message] this node sent: null when it has
  /// none (not a distant chat, a line from the history), else 0 while
  /// waiting, _delivered or _read.
  int? markOf(ChatMessage message) {
    if (message.incoming ?? true) return null;
    if (((message.chatflags ?? 0) & (_historyFlag | _systemFlag)) != 0) {
      return null;
    }
    var ref = _refOf[message];
    if (ref == null) {
      final chat = message.chatId?.distantChatId?.toLowerCase();
      final list = chat == null ? null : _sent[chat];
      if (list == null || list.isEmpty) return null;
      // The sent reference of the same text, the closest in time: the app
      // keeps its own copy of what it sent, the core announces its own.
      final text = message.msg ?? '';
      final time = message.sendTime ?? 0;
      _SentRef? best;
      for (final s in list) {
        if (s.text != text) continue;
        if (best == null || (s.time - time).abs() < (best.time - time).abs()) {
          best = s;
        }
      }
      if (best == null) return null;
      list.remove(best);
      ref = best.ref;
      _refOf[message] = ref;
    }
    return _state[ref] ?? 0;
  }

  /// The received message [message] is on screen: tell its author it was
  /// read, when this node sends read receipts.
  void shown(ChatMessage message) {
    if (_sendReadReceipts != true || !(message.incoming ?? true)) return;
    final ref = _refOf[message];
    final chat = message.chatId?.distantChatId?.toLowerCase();
    if (ref == null || chat == null || _marked.contains(ref)) return;
    final refJson = _refJson(ref);
    if (refJson == null) return;
    _toMark.putIfAbsent(chat, () => {})[ref] = refJson;
    _scheduleMark();
  }

  void _scheduleMark() {
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return; // sent when the app comes back to the screen
    }
    _markTimer ??= Timer(const Duration(milliseconds: 500), _sendMarks);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _toMark.isNotEmpty) {
      _scheduleMark();
    }
  }

  Future<void> _sendMarks() async {
    _markTimer = null;
    final authToken = _authToken;
    if (authToken == null) return;
    final batches = Map.of(_toMark);
    _toMark.clear();
    for (final entry in batches.entries) {
      _marked.addAll(entry.value.keys);
      try {
        await rsApiCall(
          '/rsChats/markChatMessagesRead',
          authToken: authToken,
          params: {
            'chat_id': ChatId(
              type: ChatIdType.type2,
              distantChatId: entry.key,
            ).toJson(),
            'msgs': entry.value.values.toList(),
          },
        );
      } catch (e) {
        debugPrint('Read receipts: could not mark messages read: $e');
      }
    }
  }

  static int _number(dynamic v) {
    if (v is int) return v;
    if (v is Map) return int.tryParse('${v['xstr64'] ?? v['xint64']}') ?? 0;
    return int.tryParse('$v') ?? 0;
  }

  static String? _distantId(dynamic chatId) {
    if (chatId is! Map) return null;
    final id = '${chatId['distant_chat_id'] ?? ''}'.toLowerCase();
    return id.isEmpty || RegExp(r'^0+$').hasMatch(id) ? null : id;
  }

  /// "author:id" of an RsChatMsgRef, null for the null reference.
  static String? _refKey(dynamic ref) {
    if (ref is! Map) return null;
    final author = '${ref['author'] ?? ''}'.toLowerCase();
    final idValue = ref['id'];
    final id = idValue is Map ? '${idValue['xstr64'] ?? ''}' : '$idValue';
    if (id.isEmpty || id == '0' || id == 'null') return null;
    return '$author:$id';
  }

  static Map<String, dynamic>? _refJson(String key) {
    final at = key.indexOf(':');
    if (at < 0) return null;
    // The core reads a 64 bit integer from its string when the object has
    // no integer: a Dart int cannot hold the upper half of the uint64 range.
    return {
      'author': key.substring(0, at),
      'id': {'xstr64': key.substring(at + 1)},
    };
  }
}

class _SentRef {
  _SentRef(this.text, this.time, this.ref);

  final String text;
  final int time;
  final String ref;
}

/// The mark after the time of a message sent in a distant chat: three dots
/// while waiting, one check once delivered, two blue checks once read.
class ReceiptMark extends StatelessWidget {
  const ReceiptMark(this.message, {super.key, this.color});

  final ChatMessage message;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ChatReceipts.instance,
      builder: (context, _) {
        final mark = ChatReceipts.instance.markOf(message);
        if (mark == null) return const SizedBox.shrink();
        final grey =
            color ?? Theme.of(context).colorScheme.onSurface.withAlpha(128);
        final (icon, tint, tip) = switch (mark) {
          ChatReceipts._read => (Icons.done_all, Colors.blue, 'Read'),
          ChatReceipts._delivered => (Icons.done, grey, 'Delivered'),
          _ => (Icons.more_horiz, grey, 'Sent, not delivered yet'),
        };
        return Padding(
          padding: const EdgeInsets.only(left: 3),
          child: Tooltip(
            message: tip,
            child: Icon(icon, size: 14, color: tint),
          ),
        );
      },
    );
  }
}

/// Chat settings: whether this node tells the authors of distant chat
/// messages that it has read them. Off by default, in the core's settings.
class ReadReceiptsCard extends StatefulWidget {
  const ReadReceiptsCard({super.key});

  @override
  State<ReadReceiptsCard> createState() => _ReadReceiptsCardState();
}

class _ReadReceiptsCardState extends State<ReadReceiptsCard> {
  bool? _enabled;
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    ChatReceipts.instance._authToken ??=
        Provider.of<AccountCredentials>(context, listen: false).authtoken;
    unawaited(_load());
  }

  Future<void> _load() async {
    final enabled = await ChatReceipts.instance.getSendReadReceipts();
    if (!mounted) return;
    setState(() {
      _enabled = enabled;
      _busy = false;
    });
  }

  Future<void> _set(bool value) async {
    setState(() => _busy = true);
    try {
      await ChatReceipts.instance.setSendReadReceipts(value);
      if (mounted) setState(() => _enabled = value);
    } catch (e) {
      debugPrint('Read receipts: could not change the setting: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not change the read receipts.')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: theme.colorScheme.outlineVariant.withAlpha(128),
        ),
      ),
      color: theme.colorScheme.surfaceContainerHighest.withAlpha(50),
      child: SwitchListTile(
        title: const Text(
          'Send read receipts',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          _enabled == null && !_busy
              ? 'Not available with this core'
              : 'In distant chats, tell the author when you have read '
                  'a message',
        ),
        value: _enabled ?? false,
        activeThumbColor: theme.colorScheme.primary,
        onChanged: _busy || _enabled == null ? null : _set,
        secondary: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: Colors.blue.withAlpha(30),
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.done_all, color: Colors.blue),
        ),
      ),
    );
  }
}
