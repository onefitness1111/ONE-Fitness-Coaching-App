import "package:flutter/material.dart";
import "../motion/motion.dart";
import "../theme/app_colors.dart";
import "../utils/package_expiry.dart";
import "widgets.dart";

/// Gold notice that a package has expired, with a way to buy a new one.
class ExpiredPackageNotice extends StatelessWidget {
  const ExpiredPackageNotice({super.key, required this.expired, this.onBuy});

  final ExpiredPackage expired;
  final VoidCallback? onBuy;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: motionLuxury,
      curve: motionLuxuryCurve,
      builder: (context, value, child) => Opacity(opacity: value, child: child),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.card,
          border: Border.all(color: AppColors.gold),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              expiredPackageHeadline(expired),
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.txt),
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
    );
  }
}
