import "package:flutter/material.dart";

import "../theme/app_colors.dart";
import "../utils/package_expiry.dart";

/// Gold line that makes a package end date obvious: "Ends Jun 2, 2027 · 36 sessions left".
class PackageEndDateLine extends StatelessWidget {
  const PackageEndDateLine({
    super.key,
    required this.endsAt,
    required this.sessionsLeft,
    this.padding = const EdgeInsets.only(top: 6),
  });

  final String endsAt;
  final int sessionsLeft;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Text(
        packageEndsLine(endsAt: endsAt, sessionsLeft: sessionsLeft),
        maxLines: 3,
        softWrap: true,
        style: TextStyle(
          fontSize: 12,
          color: AppColors.warning,
          fontWeight: FontWeight.w700,
          height: 1.35,
        ),
      ),
    );
  }
}
