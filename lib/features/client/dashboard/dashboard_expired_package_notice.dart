import "package:flutter/material.dart";

import "../../../core/motion/smooth_collapse.dart";
import "../../../core/utils/expired_package_dismiss.dart";
import "../../../core/utils/package_expiry.dart";
import "../../../core/widgets/expired_package_notice.dart";

/// Dashboard-only expired-package card. The close control remembers this
/// enrollment locally so the card stays hidden after a restart. Booking
/// and the Membership Hub keep using [ExpiredPackageNotice] with no X.
class DashboardExpiredPackageNotice extends StatefulWidget {
  const DashboardExpiredPackageNotice({
    super.key,
    required this.expired,
    required this.userId,
    this.onBuy,
  });

  final ExpiredPackage expired;
  final String userId;
  final VoidCallback? onBuy;

  @override
  State<DashboardExpiredPackageNotice> createState() =>
      _DashboardExpiredPackageNoticeState();
}

class _DashboardExpiredPackageNoticeState
    extends State<DashboardExpiredPackageNotice> {
  bool _ready = false;
  bool _visible = false;
  int _generation = 0;

  String get _dismissId => expiredPackageDismissId(widget.expired);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(DashboardExpiredPackageNotice oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (expiredPackageDismissId(oldWidget.expired) == _dismissId &&
        oldWidget.userId == widget.userId) {
      return;
    }
    _ready = false;
    _visible = false;
    _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    final dismissed = await ExpiredPackageDismissStore.isDismissed(
      widget.userId,
      _dismissId,
    );
    if (!mounted || generation != _generation) return;
    setState(() {
      _ready = true;
      _visible = !dismissed;
    });
  }

  Future<void> _dismiss() async {
    if (!_visible) return;
    setState(() => _visible = false);
    await ExpiredPackageDismissStore.dismiss(widget.userId, _dismissId);
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) return const SizedBox.shrink();
    return SmoothListColumn(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_visible)
          SmoothListEntry(
            id: _dismissId,
            child: ExpiredPackageNotice(
              expired: widget.expired,
              onBuy: widget.onBuy,
              onDismiss: _dismiss,
            ),
          ),
      ],
    );
  }
}
