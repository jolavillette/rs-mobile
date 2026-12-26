import 'dart:async';

import 'package:flutter/material.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/mobile_services.dart';
import 'package:retroshare/apiUtils/service_ids.dart';
import 'package:retroshare/common/rs_tokens.dart';
import 'package:retroshare/provider/auth.dart';
import 'package:retroshare/provider/identity.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';

/// The page a circle link (retroshare://circle?name=&id=) opens: the
/// circle's name, kind and members, and what the active identity can do:
/// ask to join, accept an invitation, cancel its request or leave
/// (rsGxsCircles getCircleDetails, requestCircleMembership,
/// cancelCircleMembership). Circles come from the friends while the Circles
/// service is on; it is off on a phone unless the user turns it on.
class CircleLinkScreen extends StatefulWidget {
  const CircleLinkScreen({required this.circleId, this.name = '', super.key});

  final String circleId;

  /// The name the link gives, shown until the circle is found.
  final String name;

  @override
  State<CircleLinkScreen> createState() => _CircleLinkScreenState();
}

// Subscription flags of an identity in a circle (rsgxscircles.h).
const _inAdminList = 0x0001;
const _subscribed = 0x0002;

// RsGxsCircleType values whose members are identities, which can ask to join.
const _publicCircle = 1;
const _externalCircle = 2;
const _selfCircle = 5;

enum _State { loading, serviceOff, waiting, notFound, found, error }

class _CircleLinkScreenState extends State<CircleLinkScreen> {
  _State _state = _State.loading;
  String _error = '';
  Map<dynamic, dynamic> _details = const {};
  List<String> _memberNames = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  AuthToken? get _token =>
      Provider.of<AccountCredentials>(context, listen: false).authtoken;

  Future<bool> _serviceOn(AuthToken token) async {
    final permissions = await RsServiceControl.getServicePermissions(
      rsFullServiceId(RsServiceTypes.circles),
      token,
    );
    return isServiceOn(permissions);
  }

  /// The circle's details, or null when this phone does not have it.
  Future<Map<dynamic, dynamic>?> _fetch(AuthToken token) async {
    final answer = await rsApiCall(
      '/rsGxsCircles/getCircleDetails',
      authToken: token,
      params: {'id': widget.circleId},
    );
    final details = answer['details'];
    if (answer['retval'] != true || details is! Map) return null;
    return details;
  }

  Future<void> _load({bool wait = true}) async {
    final token = _token;
    if (token == null) return;
    setState(() => _state = _State.loading);
    try {
      if (!await _serviceOn(token)) {
        if (mounted) setState(() => _state = _State.serviceOff);
        return;
      }
      var details = await _fetch(token);
      // Not on the phone yet: the friends send their circles a little later.
      for (var i = 0; wait && details == null && i < 6; i++) {
        if (!mounted) return;
        if (i == 0) setState(() => _state = _State.waiting);
        await Future<void>.delayed(const Duration(seconds: 5));
        details = await _fetch(token);
      }
      if (!mounted) return;
      if (details == null) {
        setState(() => _state = _State.notFound);
        return;
      }
      // Asked all at once: getIdDetails waits up to 2 s for each member the
      // core does not know, who is then shown by the id.
      final ids = _ids(details['mAllowedGxsIds']).take(30).toList();
      final found = await Future.wait([
        for (final id in ids) getIdDetails(id, token),
      ]);
      final names = [
        for (var i = 0; i < ids.length; i++)
          found[i].item1 && (found[i].item2.name ?? '').isNotEmpty
              ? found[i].item2.name!
              : ids[i],
      ];
      if (!mounted) return;
      setState(() {
        _details = details!;
        _memberNames = names;
        _state = _State.found;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _state = _State.error;
      });
    }
  }

  List<String> _ids(Object? list) =>
      list is List ? list.map((e) => '$e').toList() : const [];

  /// The subscription flags of [gxsId]: the JSON API writes a std::map as a
  /// list of {key, value}.
  int _flagsOf(String gxsId) {
    final flags = _details['mSubscriptionFlags'];
    Object? value;
    if (flags is List) {
      for (final pair in flags.whereType<Map<dynamic, dynamic>>()) {
        if ('${pair['key']}' == gxsId) value = pair['value'];
      }
    } else if (flags is Map) {
      value = flags[gxsId];
    }
    return value is int ? value : int.tryParse('$value') ?? 0;
  }

  Future<void> _turnOn() async {
    final token = _token;
    final locationId = Provider.of<AccountCredentials>(context, listen: false)
        .loggedinAccount
        ?.locationId;
    if (token == null || locationId == null) return;
    setState(() => _state = _State.loading);
    try {
      final service = rsFullServiceId(RsServiceTypes.circles);
      if (!await RsServiceControl.setServiceEnabled(service, true, token)) {
        throw Exception('the core refused');
      }
      // Remembered for this node, or the next login turns it off again.
      await setOptedIn(locationId, RsServiceTypes.circles, true);
    } catch (e) {
      unawaited(Fluttertoast.showToast(msg: 'Could not turn Circles on: $e'));
    }
    await _load();
  }

  Future<void> _membership(String call, String done) async {
    final token = _token;
    final me =
        Provider.of<Identities>(context, listen: false).currentIdentity?.mId;
    if (token == null || me == null) return;
    setState(() => _busy = true);
    try {
      final answer = await rsApiCall(
        '/rsGxsCircles/$call',
        authToken: token,
        params: {'ownGxsId': me, 'circleId': widget.circleId},
      );
      unawaited(
        Fluttertoast.showToast(
          msg: answer['retval'] == true ? done : 'The core refused.',
        ),
      );
    } catch (e) {
      unawaited(Fluttertoast.showToast(msg: 'Failed: $e'));
    }
    // The core updates the circle a moment later.
    await Future<void>.delayed(const Duration(seconds: 2));
    if (!mounted) return;
    setState(() => _busy = false);
    await _load(wait: false);
  }

  String _kind(int type) => switch (type) {
        _publicCircle => 'Public circle',
        _externalCircle || _selfCircle => 'Circle of identities',
        3 => 'Circle of friend nodes',
        4 => 'Local circle',
        6 => 'Circle of your own nodes',
        _ => 'Circle',
      };

  @override
  Widget build(BuildContext context) {
    final name = '${_details['mCircleName'] ?? ''}'.trim();
    return Scaffold(
      appBar: AppBar(
        title: Text(
          name.isNotEmpty
              ? name
              : widget.name.isNotEmpty
                  ? widget.name
                  : 'Circle',
        ),
      ),
      body: _body(context),
    );
  }

  Widget _text(String text, {bool title = false}) {
    final rs = context.rs;
    return Padding(
      padding: const EdgeInsets.only(bottom: RsScale.s3),
      child: Text(
        text,
        style: TextStyle(
          fontSize: title ? RsScale.tH3 : RsScale.tBody,
          color: title ? rs.ink : rs.inkBody,
        ),
      ),
    );
  }

  Widget _page(List<Widget> children) => ListView(
        padding: const EdgeInsets.all(RsScale.s5),
        children: children,
      );

  Widget _body(BuildContext context) {
    switch (_state) {
      case _State.loading:
        return const Center(child: CircularProgressIndicator());
      case _State.waiting:
        return _page([
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: RsScale.s4),
          _text('This circle is not on this phone yet: waiting for your '
              'friends to send it...'),
        ]);
      case _State.error:
        return _page([_text('Cannot open this circle: $_error')]);
      case _State.serviceOff:
        return _page([
          _text('Circles are off on this phone.', title: true),
          _text('Turned on, this phone gets the circles of its friends. It '
              'uses some mobile data and storage. You can turn it off again '
              'in Preferences, Permissions.'),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton(
              onPressed: _turnOn,
              child: const Text('Turn on Circles'),
            ),
          ),
        ]);
      case _State.notFound:
        return _page([
          _text('This circle is not on this phone yet.', title: true),
          _text('Circles come from your friends: none of those online has '
              'sent it so far. It can take a few minutes after Circles is '
              'turned on.'),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              onPressed: _load,
              child: const Text('Look again'),
            ),
          ),
        ]);
      case _State.found:
        return _found(context);
    }
  }

  Widget _found(BuildContext context) {
    final type = _details['mCircleType'] is int
        ? _details['mCircleType'] as int
        : int.tryParse('${_details['mCircleType']}') ?? 0;
    final members = _ids(_details['mAllowedGxsIds']);
    final nodes = _ids(_details['mAllowedNodes']);
    final current = context.watch<Identities>().currentIdentity;
    final me = current?.mId ?? '';
    final flags = _flagsOf(me);
    final invited = flags & _inAdminList != 0;
    final requested = flags & _subscribed != 0;
    final byRequest =
        type == _publicCircle || type == _externalCircle || type == _selfCircle;

    String state;
    Widget? action;
    if (_details['mAmIAdmin'] == true) {
      state = 'You manage this circle.';
    } else if (!byRequest) {
      state = 'Its members are chosen by its administrator: it cannot be '
          'joined on request.';
    } else if (invited && requested) {
      state = '${current?.name ?? 'Your identity'} is a member.';
      action = OutlinedButton(
        onPressed: _busy
            ? null
            : () => _membership('cancelCircleMembership', 'You left it.'),
        child: const Text('Leave the circle'),
      );
    } else if (invited) {
      state = '${current?.name ?? 'Your identity'} is invited.';
      action = FilledButton(
        onPressed: _busy
            ? null
            : () => _membership('requestCircleMembership', 'Accepted.'),
        child: const Text('Accept'),
      );
    } else if (requested) {
      state = 'The request of ${current?.name ?? 'your identity'} waits for '
          "the circle's administrator.";
      action = OutlinedButton(
        onPressed: _busy
            ? null
            : () =>
                _membership('cancelCircleMembership', 'Request cancelled.'),
        child: const Text('Cancel the request'),
      );
    } else {
      state = '${current?.name ?? 'Your identity'} is not a member'
          '${_details['mAmIAllowed'] == true ? ', another of your identities is' : ''}.';
      action = FilledButton(
        onPressed: _busy
            ? null
            : () => _membership(
                  'requestCircleMembership',
                  "Asked: the circle's administrator decides.",
                ),
        child: const Text('Ask to join'),
      );
    }

    return _page([
      _text(_kind(type)),
      _text(state, title: true),
      if (action != null)
        Align(alignment: Alignment.centerLeft, child: action),
      const SizedBox(height: RsScale.s3),
      _text('The forums and channels restricted to this circle reach only its '
          'members: they appear on this phone once one of your identities is '
          'a member.'),
      const SizedBox(height: RsScale.s2),
      if (members.isNotEmpty) ...[
        _text('${members.length} member${members.length == 1 ? '' : 's'}',
            title: true,),
        for (final member in _memberNames)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.person_outline),
            title: Text(member),
          ),
        if (members.length > _memberNames.length)
          _text('and ${members.length - _memberNames.length} more.'),
      ] else if (nodes.isNotEmpty)
        _text('${nodes.length} friend node${nodes.length == 1 ? '' : 's'}.')
      else
        _text('No member yet.'),
    ]);
  }
}
