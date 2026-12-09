import 'package:flutter/material.dart';
import 'package:retroshare/common/rs_tokens.dart';

/// One entry of the [ScrollNavBar].
class ScrollNavItem {
  const ScrollNavItem({
    required this.label,
    required this.icon,
    required this.onTap,
    this.selectedIcon,
    this.color,
  });

  final String label;
  final Widget icon;
  final Widget? selectedIcon;
  final VoidCallback onTap;

  /// Ink of an entry that is not a page, as Quit.
  final Color? color;
}

/// The bottom navigation of the home: every entry of the menu on one line,
/// scrolled sideways when the screen is too narrow for all of them. The
/// entries are narrow enough for the next one to show at the edge, and an
/// edge that hides entries shows an arrow: a user who scrolled to Quit must
/// still see that Home, with Add Friend, is further left.
class ScrollNavBar extends StatefulWidget {
  const ScrollNavBar({
    required this.items,
    required this.selectedIndex,
    super.key,
  });

  final List<ScrollNavItem> items;
  final int selectedIndex;

  @override
  State<ScrollNavBar> createState() => _ScrollNavBarState();
}

class _ScrollNavBarState extends State<ScrollNavBar> {
  static const double _itemWidth = 72;
  static const double _height = 64;

  final List<GlobalKey> _keys = [];
  final ScrollController _scroll = ScrollController();
  bool _moreLeft = false;
  bool _moreRight = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_updateHints);
    _showSelected();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Shows the arrow of each edge that hides entries.
  void _updateHints() {
    if (!mounted || !_scroll.hasClients) return;
    final position = _scroll.position;
    final left = position.pixels > 1;
    final right = position.pixels < position.maxScrollExtent - 1;
    if (left != _moreLeft || right != _moreRight) {
      setState(() {
        _moreLeft = left;
        _moreRight = right;
      });
    }
  }

  /// Scrolls most of a screen width towards the hidden entries.
  void _page(int direction) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final target = (position.pixels +
            direction * position.viewportDimension * 0.8)
        .clamp(0.0, position.maxScrollExtent);
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  @override
  void didUpdateWidget(ScrollNavBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex) _showSelected();
  }

  /// Scrolls the selected entry into view, once it is laid out.
  void _showSelected() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.selectedIndex >= _keys.length) return;
      final entry = _keys[widget.selectedIndex].currentContext;
      if (entry == null) return;
      Scrollable.ensureVisible(
        entry,
        alignment: 0.5,
        duration: const Duration(milliseconds: 200),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final rs = context.rs;
    while (_keys.length < widget.items.length) {
      _keys.add(GlobalKey());
    }
    return Material(
      color: rs.surface,
      child: SafeArea(
        top: false,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: rs.lineSoft)),
          ),
          child: SizedBox(
            height: _height,
            child: LayoutBuilder(
              builder: (context, constraints) => Stack(
                children: [
                  // A new size (rotation, first layout) changes what the
                  // edges hide without any scrolling.
                  NotificationListener<ScrollMetricsNotification>(
                    onNotification: (_) {
                      WidgetsBinding.instance
                          .addPostFrameCallback((_) => _updateHints());
                      return false;
                    },
                    child: SingleChildScrollView(
                      controller: _scroll,
                      scrollDirection: Axis.horizontal,
                      child: ConstrainedBox(
                        // Few entries on a wide bar are spread over its width.
                        constraints:
                            BoxConstraints(minWidth: constraints.maxWidth),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                          children: [
                            for (var i = 0; i < widget.items.length; i++)
                              _entry(context, i),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (_moreLeft)
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      child: _edgeHint(context, left: true),
                    ),
                  if (_moreRight)
                    Positioned(
                      right: 0,
                      top: 0,
                      bottom: 0,
                      child: _edgeHint(context, left: false),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// An arrow on a fade at the edge that hides entries; a tap scrolls
  /// towards them.
  Widget _edgeHint(BuildContext context, {required bool left}) {
    final rs = context.rs;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _page(left ? -1 : 1),
      child: Container(
        width: 36,
        alignment: left ? Alignment.centerLeft : Alignment.centerRight,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: left ? Alignment.centerLeft : Alignment.centerRight,
            end: left ? Alignment.centerRight : Alignment.centerLeft,
            colors: [rs.surface, rs.surface.withValues(alpha: 0)],
            stops: const [0.45, 1],
          ),
        ),
        child: Icon(
          left ? Icons.chevron_left : Icons.chevron_right,
          size: 26,
          color: rs.ink,
        ),
      ),
    );
  }

  Widget _entry(BuildContext context, int index) {
    final rs = context.rs;
    final item = widget.items[index];
    final selected = index == widget.selectedIndex;
    final ink = item.color ?? (selected ? rs.ink : rs.inkDim);
    return InkWell(
      key: _keys[index],
      onTap: item.onTap,
      child: SizedBox(
        width: _itemWidth,
        height: _height,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 56,
              height: 30,
              decoration: BoxDecoration(
                color: selected ? rs.selectSoft : Colors.transparent,
                borderRadius: BorderRadius.circular(RsScale.rFull),
              ),
              child: IconTheme.merge(
                data: IconThemeData(color: ink, size: 24),
                child: Center(
                  child: selected ? item.selectedIcon ?? item.icon : item.icon,
                ),
              ),
            ),
            const SizedBox(height: RsScale.s1),
            Text(
              item.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: RsScale.tMicro,
                fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                color: ink,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
