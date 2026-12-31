import "package:flutter/material.dart";
import "package:lucide_flutter/lucide_flutter.dart";
import "../motion/motion.dart";
import "../theme/app_colors.dart";
import "../utils/package_expiry.dart";
import "widgets.dart";

/// Gold notice that a package has expired, with a way to buy a new one.
///
/// [onDismiss] is only passed from the client dashboard. Booking and the
/// Membership Hub keep the notice without a close control so the client
/// still sees why they cannot book.
class ExpiredPackageNotice extends StatelessWidget {
  const ExpiredPackageNotice({
    super.key,
    required this.expired,
    this.onBuy,
    this.onDismiss,
  });

  final ExpiredPackage expired;
  final VoidCallback? onBuy;
  final VoidCallback? onDismiss;

  static const dismissHitSize = 44.0;

  @override
  Widget build(BuildContext context) {
    final dismissible = onDismiss != null;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: motionLuxury,
      curve: motionLuxuryCurve,
      builder: (context, value, child) => Opacity(opacity: value, child: child),
      child: Container(
        width: double.infinity,
        padding: dismissible
            ? const EdgeInsets.fromLTRB(16, 8, 4, 16)
            : const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.card,
          border: Border.all(color: AppColors.gold),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Stack(
          children: [
            Padding(
              padding: EdgeInsets.only(
                top: dismissible ? 8 : 0,
                right: dismissible ? 12 : 0,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: EdgeInsets.only(right: dismissible ? 36 : 0),
                    child: Text(
                      expiredPackageHeadline(expired),
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.txt),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    expiredPackagePrompt(expired),
                    style: TextStyle(fontSize: 12.5, color: AppColors.warning, height: 1.45),
                  ),
                  if (onBuy != null) ...[
                    const SizedBox(height: 14),
                    BtnGold(full: true, onPressed: onBuy, child: const Text("Buy a new package")),
                  ],
                ],
              ),
            ),
            if (dismissible)
              Positioned(
                top: 0,
                right: 0,
                child: SizedBox(
                  width: dismissHitSize,
                  height: dismissHitSize,
                  child: IconButton(
                    key: const Key("expired-package-dismiss"),
                    tooltip: "Dismiss",
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: dismissHitSize,
                      height: dismissHitSize,
                    ),
                    onPressed: onDismiss,
                    icon: Icon(LucideIcons.x, size: 16, color: AppColors.mute),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
