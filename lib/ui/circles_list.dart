import 'dart:async';

import 'package:flutter/material.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:provider/provider.dart';
import 'package:retroshare/apiUtils/gxs_sync.dart';
import 'package:retroshare/apiUtils/service_ids.dart';
import 'package:retroshare/common/rs_tokens.dart';
import 'package:retroshare/provider/auth.dart';
import 'package:retroshare/provider/identity.dart';
import 'package:retroshare/ui/circle_link_screen.dart';
import 'package:retroshare_api_wrapper/retroshare.dart';

/// People > Circles: the circles this phone knows (they come from the
/// friends while the Circles service is on), each with what the active
/// identity is in it: manager, member, invited, request waiting. A tap opens
/// the circle's page (CircleLinkScreen), where it can ask to join, accept,
/// cancel or leave. Sync, above the list, or pulling it down asks the
/// friends online for their circles at once.
class CirclesList extends StatefulWidget {
  const CirclesList({this.search = '', super.key});

  /// Only the circles whose name contains it (case ignored).
  final String search;

  @override
  State<CirclesList> createState() => _CirclesListState();
}

/// What the active identity is in a circle, most important first.
enum _Standing {
  manager('You manage it'),
  member('Member'),
  invited('Invited: open it to accept'),
  requested('Your request waits'),
  otherMember('Another of your identities is a member'),
  none('');

  const _Standing(this.label);

  final String label;
}

class _Circle {
  _Circle(
    this.id,
    this.name,
    this.type,
    this.standing,
    this.members, {
    this.detailed = true,
  });

  final String id;
  final String name;
  final int type;
  final _Standing standing;
  final int members;

  /// False when the core gave no details: it answers so while it loads the
  /// circle into its cache.
  final bool detailed;
}

// Subscription flags of an identity in a circle (rsgxscircles.h).
const _inAdminList = 0x0001;
const _subscribed = 0x0002;

String _kind(int type) => switch (type) {
      1 => 'Public circle',
      2 || 5 => 'Circle of identities',
      3 => 'Circle of friend nodes',
      4 => 'Local circle',
      6 => 'Circle of your own nodes',
      _ => 'Circle',
    };

class _CirclesListState extends State<CirclesList> {
  bool _loading = true;
  bool _serviceOn = true;
  String? _error;
  List<_Circle> _circles = const [];
  final List<Timer> _reloads = [];

  // A circle the core is still loading comes without its details: the list
  // is read again 5 s later (the core loads circles at most every 5 s), up
  // to _detailRetriesMax times in a row.
  static const _detailRetryDelay = Duration(seconds: 5);
  static const _detailRetriesMax = 4;
  int _detailRetries = 0;
  Timer? _detailRetry;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    for (final t in _reloads) {
      t.cancel();
    }
    _detailRetry?.cancel();
    super.dispose();
  }

  AuthToken? get _token =>
      Provider.of<AccountCredentials>(context, listen: false).authtoken;

  /// Reads the circles again; quiet keeps the list on screen meanwhile.
  /// retry marks a read made for the circles that came without details;
  /// any other read gives the retries a new start.
  Future<void> _load({bool quiet = false, bool retry = false}) async {
    if (!retry) _detailRetries = 0;
    final token = _token;
    final me =
        Provider.of<Identities>(context, listen: false).currentIdentity?.mId;
    if (token == null) return;
    if (!quiet) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final permissions = await RsServiceControl.getServicePermissions(
        rsFullServiceId(RsServiceTypes.circles),
        token,
      );
      final allowed = permissions['mPeersAllowed'];
      final on = permissions['mDefaultAllowed'] == true ||
          (allowed is List && allowed.isNotEmpty);
      if (!on) {
        if (mounted) {
          setState(() {
            _serviceOn = false;
            _loading = false;
          });
        }
        return;
      }
      final summaries = await rsApiCall(
        '/rsGxsCircles/getCirclesSummaries',
        authToken: token,
      );
      final metas = [
        for (final m in (summaries['circles'] as List?) ?? const [])
          if (m is Map) m,
      ];
      // The details (members, flags) of each, at most 8 asked at once.
      final circles = <_Circle>[];
      for (var i = 0; i < metas.length; i += 8) {
        circles.addAll(
          await Future.wait(
            metas.skip(i).take(8).map((m) => _details(token, m, me)),
          ),
        );
      }
      circles.sort((a, b) {
        final byStanding = a.standing.index.compareTo(b.standing.index);
        return byStanding != 0
            ? byStanding
            : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
      if (!mounted) return;
      setState(() {
        _serviceOn = true;
        _circles = circles;
        _error = null;
        _loading = false;
      });
      if (circles.any((c) => !c.detailed)) _retryForDetails();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  /// Reads the list again a little later for the circles that came without
  /// their details, unless such a read is already planned or the retries
  /// are used up.
  void _retryForDetails() {
    if (_detailRetries >= _detailRetriesMax ||
        (_detailRetry?.isActive ?? false)) {
      return;
    }
    _detailRetries++;
    _detailRetry = Timer(_detailRetryDelay, () {
      if (mounted) unawaited(_load(quiet: true, retry: true));
    });
  }

  Future<_Circle> _details(AuthToken token, Map meta, String? me) async {
    final id = '${meta['mGroupId']}';
    final name = '${meta['mGroupName'] ?? ''}';
    try {
      final answer = await rsApiCall(
        '/rsGxsCircles/getCircleDetails',
        authToken: token,
        params: {'id': id},
      );
      final d = answer['details'];
      if (answer['retval'] != true || d is! Map) {
        return _Circle(id, name, 0, _Standing.none, 0, detailed: false);
      }
      final type = d['mCircleType'] is int
          ? d['mCircleType'] as int
          : int.tryParse('${d['mCircleType']}') ?? 0;
      final members = (d['mAllowedGxsIds'] as List?)?.length ??
          (d['mAllowedNodes'] as List?)?.length ??
          0;
      var flags = 0;
      final all = d['mSubscriptionFlags'];
      if (all is List) {
        for (final pair in all.whereType<Map<dynamic, dynamic>>()) {
          if ('${pair['key']}' == me) flags = int.tryParse('${pair['value']}') ?? 0;
        }
      } else if (all is Map && me != null) {
        flags = int.tryParse('${all[me]}') ?? 0;
      }
      final invited = flags & _inAdminList != 0;
      final requested = flags & _subscribed != 0;
      final standing = d['mAmIAdmin'] == true
          ? _Standing.manager
          : invited && requested
              ? _Standing.member
              : invited
                  ? _Standing.invited
                  : requested
                      ? _Standing.requested
                      : d['mAmIAllowed'] == true
                          ? _Standing.otherMember
                          : _Standing.none;
      return _Circle(
        id,
        name.isNotEmpty ? name : '${d['mCircleName'] ?? ''}',
        type,
        standing,
        members,
      );
    } catch (_) {
      return _Circle(id, name, 0, _Standing.none, 0, detailed: false);
    }
  }

  /// Sync or pulled down: the friends online are asked for their circles,
  /// then the list is read again. The list does not follow the circles that
  /// arrive: it is read again a few seconds later, twice.
  Future<void> _sync({bool tapped = false}) async {
    final token = _token;
    if (token == null) return;
    final asked = await requestCirclesSync(token);
    if (tapped) {
      unawaited(
        Fluttertoast.showToast(
          msg: asked
              ? 'The friends online were asked for their circles.'
              : 'This version of the core cannot ask for the circles now.',
        ),
      );
    }
    await _load(quiet: true);
    for (final t in _reloads) {
      t.cancel();
    }
    _reloads
      ..clear()
      ..addAll([
        for (final s in const [5, 15])
          Timer(Duration(seconds: s), () {
            if (mounted) unawaited(_load(quiet: true));
          }),
      ]);
  }

  Future<void> _turnOn() async {
    final token = _token;
    if (token == null) return;
    setState(() => _loading = true);
    try {
      if (!await RsServiceControl.setServiceEnabled(
        rsFullServiceId(RsServiceTypes.circles),
        true,
        token,
      )) {
        throw Exception('the core refused');
      }
    } catch (e) {
      unawaited(Fluttertoast.showToast(msg: 'Could not turn Circles on: $e'));
    }
    await _load();
  }

  Future<void> _open(_Circle circle) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CircleLinkScreen(circleId: circle.id, name: circle.name),
      ),
    );
    if (mounted) await _load();
  }

  Widget _message(BuildContext context, String text, {Widget? action}) {
    final rs = context.rs;
    return ListView(
      padding: const EdgeInsets.all(RsScale.s5),
      children: [
        Text(text, style: TextStyle(fontSize: RsScale.tBody, color: rs.inkBody)),
        if (action != null) ...[
          const SizedBox(height: RsScale.s4),
          Align(alignment: Alignment.centerLeft, child: action),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return _message(context, 'Cannot read the circles: $_error');
    }
    if (!_serviceOn) {
      return _message(
        context,
        'Circles are off on this phone (Preferences, Permissions): it does not '
        "get your friends' circles, and the forums and channels restricted to "
        'a circle never reach it.',
        action: FilledButton(
          onPressed: _turnOn,
          child: const Text('Turn on Circles'),
        ),
      );
    }
    final search = widget.search.trim().toLowerCase();
    final shown = search.isEmpty
        ? _circles
        : _circles.where((c) => c.name.toLowerCase().contains(search)).toList();
    final rs = context.rs;
    final syncRow = Align(
      alignment: Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          RsScale.s4,
          RsScale.s2,
          RsScale.s2,
          0,
        ),
        child: TextButton.icon(
          icon: const Icon(Icons.sync),
          label: const Text('Sync'),
          onPressed: () => _sync(tapped: true),
        ),
      ),
    );
    final body = shown.isEmpty
        ? ListView(
            children: [
              syncRow,
              Padding(
                padding: const EdgeInsets.all(RsScale.s5),
                child: Text(
                  _circles.isEmpty
                      ? 'No circle yet. Circles come from your friends: tap '
                          'Sync or pull down to ask the friends online now.'
                      : 'No circle matches the search.',
                  style: TextStyle(fontSize: RsScale.tBody, color: rs.inkBody),
                ),
              ),
            ],
          )
        : ListView.builder(
            itemCount: shown.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) return syncRow;
              final c = shown[index - 1];
              return ListTile(
                leading: Icon(
                  c.standing == _Standing.none
                      ? Icons.group_work_outlined
                      : Icons.group_work,
                ),
                title: Text(c.name.isEmpty ? c.id : c.name),
                subtitle: Text(
                  [
                    _kind(c.type),
                    '${c.members} member${c.members == 1 ? '' : 's'}',
                    if (c.standing.label.isNotEmpty) c.standing.label,
                  ].join(' · '),
                  style: TextStyle(color: rs.inkBody),
                ),
                onTap: () => _open(c),
              );
            },
          );
    return RefreshIndicator(onRefresh: _sync, child: body);
  }
}
