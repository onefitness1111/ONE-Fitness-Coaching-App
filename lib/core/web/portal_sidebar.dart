import "package:flutter/material.dart";
import "package:lucide_flutter/lucide_flutter.dart";

import "../chat/unread_dot.dart";
import "../motion/motion.dart";
import "../theme/app_colors.dart";
import "../widgets/tap_highlight.dart";
import "portal_motion.dart";

class PortalNavEntry {
  const PortalNavEntry(this.id, this.label, this.icon, {this.showUnread = false});
  final String id;
  final String label;
  final IconData icon;

  /// Green dot, same one the phone's Chat tab uses.
  final bool showUnread;
}

/// Left-hand menu for a wide browser. The phone keeps its bottom bar.
class PortalSidebar extends StatefulWidget {
  const PortalSidebar({
    super.key,
    required this.entries,
    required this.selected,
    required this.onSelect,
    this.footer,
    this.itemKey,
  });

  static const width = 248.0;

  final List<PortalNavEntry> entries;
  final String selected;
  final ValueChanged<String> onSelect;
  final Widget? footer;

  /// Optional spotlight key for a first-run how-to, looked up by entry id.
  final Key? Function(String id)? itemKey;

  @override
  State<PortalSidebar> createState() => _PortalSidebarState();
}

class _PortalSidebarState extends State<PortalSidebar> {
  final GlobalKey _listKey = GlobalKey();
  final Map<String, GlobalKey> _itemKeys = {};
  double _pillTop = 0;
  double _pillHeight = 0;
  bool _pillReady = false;

  GlobalKey _keyFor(String id) => _itemKeys.putIfAbsent(id, GlobalKey.new);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _measurePill());
  }

  @override
  void didUpdateWidget(covariant PortalSidebar oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) => _measurePill());
  }

  void _measurePill() {
    if (!mounted) return;
    final listContext = _listKey.currentContext;
    final itemContext = _itemKeys[widget.selected]?.currentContext;
    if (listContext == null || itemContext == null) return;
    final listBox = listContext.findRenderObject() as RenderBox?;
    final itemBox = itemContext.findRenderObject() as RenderBox?;
    if (listBox == null || itemBox == null || !listBox.hasSize || !itemBox.hasSize) {
      return;
    }
    final top = itemBox.localToGlobal(Offset.zero, ancestor: listBox).dy;
    final height = itemBox.size.height;
    if (_pillReady && top == _pillTop && height == _pillHeight) return;
    setState(() {
      _pillTop = top;
      _pillHeight = height;
      _pillReady = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final reduce = reduceMotionOf(context);
    return SizedBox(
      key: const Key("portal-sidebar"),
      width: PortalSidebar.width,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: AppColors.drawerBg,
          border: Border(right: BorderSide(color: AppColors.line)),
        ),
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
                child: Row(
                  children: [
                    Image.asset("assets/images/logo.png", height: 22),
                    const SizedBox(width: 10),
                    const Flexible(
                      child: Text(
                        "ONE Fitness",
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(10, 4, 10, 12),
                  children: [
                    Stack(
                      key: _listKey,
                      children: [
                        if (_pillReady)
                          AnimatedPositioned(
                            key: const Key("portal-sidebar-pill"),
                            duration: reduce ? Duration.zero : portalSidebarGlide,
                            curve: portalSidebarCurve,
                            top: _pillTop,
                            left: 0,
                            right: 0,
                            height: _pillHeight,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: AppColors.gold,
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                          ),
                        Column(
                          children: [
                            for (final entry in widget.entries)
                              Padding(
                                key: _keyFor(entry.id),
                                padding: const EdgeInsets.only(bottom: 2),
                                child: TapHighlight(
                                  key: widget.itemKey?.call(entry.id),
                                  onTap: () => widget.onSelect(entry.id),
                                  borderRadius: BorderRadius.circular(8),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
                                    decoration: BoxDecoration(
                                      color: !_pillReady && widget.selected == entry.id
                                          ? AppColors.gold
                                          : Colors.transparent,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          entry.icon,
                                          size: 18,
                                          color: widget.selected == entry.id
                                              ? AppColors.onGold
                                              : AppColors.mute,
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Text(
                                            entry.label,
                                            maxLines: 2,
                                            softWrap: true,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600,
                                              color: widget.selected == entry.id
                                                  ? AppColors.onGold
                                                  : AppColors.txt,
                                            ),
                                          ),
                                        ),
                                        if (entry.showUnread) ...[
                                          const SizedBox(width: 8),
                                          const UnreadDot(),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (widget.footer != null) widget.footer!,
            ],
          ),
        ),
      ),
    );
  }
}

class PortalSignOutButton extends StatelessWidget {
  const PortalSignOutButton({super.key, required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: TapHighlight(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
          child: Row(
            children: [
              Icon(LucideIcons.logOut, size: 16, color: AppColors.errorText),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  "Sign out",
                  maxLines: 2,
                  style: TextStyle(fontSize: 13, color: AppColors.errorText, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Puts [sidebar] beside [child] on a wide page. A narrow page is [child] alone.
class PortalBody extends StatelessWidget {
  const PortalBody({super.key, required this.wide, required this.sidebar, required this.child});

  final bool wide;
  final Widget sidebar;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!wide) return child;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        sidebar,
        Expanded(child: PortalFocusIn(child: child)),
      ],
    );
  }
}
