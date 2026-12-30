import "package:flutter/material.dart";

import "../motion/fluid_sheet.dart";
import "../motion/motion.dart";
import "../theme/app_colors.dart";
import "../utils/date_utils.dart";
import "../utils/package_expiry.dart";
import "app_buttons.dart";

/// Result of a deliberate end-date choice. [cancelled] means nothing changes.
class PackageEndDatePick {
  const PackageEndDatePick._({required this.cancelled, this.endsAt});

  const PackageEndDatePick.cancelled() : this._(cancelled: true);
  const PackageEndDatePick.none() : this._(cancelled: false);
  const PackageEndDatePick.date(String endsAt) : this._(cancelled: false, endsAt: endsAt);

  final bool cancelled;

  /// Null means no end date. Ignored when [cancelled] is true.
  final String? endsAt;
}

/// Setting or changing an end date is a deliberate action: choose a date
/// or "No end date", then confirm. The calendar never silently defaults
/// to today plus 30 days.
Future<PackageEndDatePick> pickPackageEndDate(
  BuildContext context, {
  String? currentEndsAt,
  String planName = "this package",
}) async {
  final choice = await showFluidSheet<String>(
    context: context,
    builder: (ctx) => _PackageEndDateSheet(currentEndsAt: currentEndsAt, planName: planName),
  );
  if (choice == null || !context.mounted) return const PackageEndDatePick.cancelled();

  if (choice == "none") {
    final ok = await _confirm(
      context,
      title: "No end date?",
      body: "$planName will stay open until the sessions are used. Nothing expires on a calendar day.",
      confirmLabel: "Keep no end date",
    );
    if (ok != true) return const PackageEndDatePick.cancelled();
    return const PackageEndDatePick.none();
  }

  final now = DateTime.now();
  final initial = packageEndPickerInitialDate(currentEndsAt: currentEndsAt, now: now);
  final first = DateTime(now.year - 1);
  final last = DateTime(now.year + 10);
  final picked = await showDatePicker(
    context: context,
    initialDate: initial.isBefore(first) ? first : (initial.isAfter(last) ? last : initial),
    firstDate: first,
    lastDate: last,
    helpText: "Last day this package can be used",
    confirmText: "Use this date",
    cancelText: "Cancel",
  );
  if (picked == null || !context.mounted) return const PackageEndDatePick.cancelled();

  final iso = isoDate(picked);
  final label = packageEndDateLabel(iso);
  final ok = await _confirm(
    context,
    title: "End on $label?",
    body: "$planName can be used through $label. After that day it expires, and leftover sessions can no longer be booked.",
    confirmLabel: "Save end date",
  );
  if (ok != true) return const PackageEndDatePick.cancelled();
  return PackageEndDatePick.date(iso);
}

Future<bool?> _confirm(
  BuildContext context, {
  required String title,
  required String body,
  required String confirmLabel,
}) {
  return showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: AppColors.card,
      title: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
      content: Text(body, style: const TextStyle(fontSize: 13, height: 1.4)),
      actions: [
        TextButton(
          key: const Key("package-end-confirm-cancel"),
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text("Cancel"),
        ),
        TextButton(
          key: const Key("package-end-confirm"),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(confirmLabel, style: const TextStyle(fontWeight: FontWeight.w800)),
        ),
      ],
    ),
  );
}

class _PackageEndDateSheet extends StatelessWidget {
  const _PackageEndDateSheet({required this.currentEndsAt, required this.planName});

  final String? currentEndsAt;
  final String planName;

  @override
  Widget build(BuildContext context) {
    final current = (currentEndsAt ?? "").trim();
    final hasDate = current.length >= 10;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            "ACCESS END DATE",
            style: TextStyle(fontSize: 10, color: AppColors.mute, fontWeight: FontWeight.w700, letterSpacing: 0.8),
          ),
          const SizedBox(height: 8),
          Text(
            hasDate ? "Currently ends ${packageEndDateLabel(current)}" : "No end date right now",
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            "Pick a last usable day for $planName, or keep it open with no end date. You'll confirm before anything is saved.",
            style: TextStyle(fontSize: 12, color: AppColors.mute, height: 1.4),
          ),
          const SizedBox(height: 16),
          BtnGold(
            key: const Key("package-end-choose-date"),
            full: true,
            onPressed: () {
              motionHapticSelection(context);
              Navigator.pop(context, "date");
            },
            child: Text(hasDate ? "Change the date" : "Choose a date"),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            key: const Key("package-end-no-date"),
            onPressed: () => Navigator.pop(context, "none"),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.txt,
              side: BorderSide(color: AppColors.line),
              padding: const EdgeInsets.symmetric(vertical: 12),
            ),
            child: const Text("No end date", style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          const SizedBox(height: 4),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text("Cancel", style: TextStyle(color: AppColors.mute)),
          ),
        ],
      ),
    );
  }
}
