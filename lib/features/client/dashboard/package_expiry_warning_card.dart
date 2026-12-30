import "package:flutter/material.dart";
import "package:flutter_riverpod/flutter_riverpod.dart";
import "package:shared_preferences/shared_preferences.dart";

import "../../../core/motion/crisp_entrance.dart";
import "../../../core/theme/app_colors.dart";
import "../../../core/utils/membership_utils.dart";
import "../../../core/utils/package_entry_load.dart";
import "../../../data/models/membership_plan.dart";
import "../../../core/utils/package_expiry.dart";
import "../../../core/widgets/app_card.dart";
import "../../../data/providers/client_providers.dart";

/// Gold in-app notice on the 7-day, 1-day, and last usable day of a package.
/// Email and push are sent by the server. This card is what the client still
/// sees in the app, including when the phone has no push token.
class PackageExpiryWarningCard extends ConsumerStatefulWidget {
  const PackageExpiryWarningCard({super.key, this.onRenew});

  final VoidCallback? onRenew;

  @override
  ConsumerState<PackageExpiryWarningCard> createState() => _PackageExpiryWarningCardState();
}

class _PackageExpiryWarningCardState extends ConsumerState<PackageExpiryWarningCard> {
  Set<String> _dismissed = {};

  @override
  void initState() {
    super.initState();
    _loadDismissed();
  }

  Future<void> _loadDismissed() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => _dismissed = prefs.getStringList("package_expiry_warning_dismissed")?.toSet() ?? {});
  }

  Future<void> _dismiss(PackageExpiryWarningNotice notice) async {
    final next = {..._dismissed, notice.dismissKey};
    setState(() => _dismissed = next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList("package_expiry_warning_dismissed", next.toList());
  }

  @override
  Widget build(BuildContext context) {
    final info = ref.watch(clientInfoProvider);
    final plans = ref.watch(membershipPlansProvider);
    final bookings = ref.watch(clientBookingsProvider);
    final notices = duePackageExpiryWarnings(
      info,
      plans,
      (plan) => plan.kind == PlanKind.package && !packageCountsReady(info)
          ? 999
          : sessionsRemainingBalance(info, plan, bookings),
    ).where((n) => !_dismissed.contains(n.dismissKey)).toList();
    if (notices.isEmpty) return const SizedBox.shrink();

    return Column(
      children: [
        for (final notice in notices)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: CrispEntrance(
              child: AppCard(
                borderColor: AppColors.warning,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      notice.title.toUpperCase(),
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.warning,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.6,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(notice.body, style: const TextStyle(fontSize: 14, height: 1.35)),
                    const SizedBox(height: 4),
                    Text(
                      packageEndsLine(endsAt: notice.endsAt, sessionsLeft: notice.sessionsLeft),
                      style: TextStyle(fontSize: 12, color: AppColors.warning, fontWeight: FontWeight.w700, height: 1.35),
                    ),
                    if (widget.onRenew != null) ...[
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: widget.onRenew,
                          child: Text("Renew", style: TextStyle(color: AppColors.gold, fontWeight: FontWeight.w800)),
                        ),
                      ),
                    ],
                    Align(
                      alignment: Alignment.center,
                      child: TextButton(
                        onPressed: () => _dismiss(notice),
                        child: Text("Not now", style: TextStyle(color: AppColors.mute, fontSize: 13)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
