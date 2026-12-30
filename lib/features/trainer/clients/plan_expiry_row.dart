import "package:flutter/material.dart";
import "../../../core/supabase/supabase_service.dart";
import "../../../core/theme/app_colors.dart";
import "../../../core/utils/date_utils.dart";
import "../../../core/utils/package_expiry.dart";
import "../../../core/utils/plan_snapshot.dart";
import "../../../core/widgets/package_end_date_picker.dart";
import "../../../data/models/client_info.dart";
import "../../../data/models/client_plan.dart";
import "../../../data/models/membership_plan.dart";

/// Owner-only: when this client's access to [plan] runs out. Works for
/// packages and memberships alike — it edits the `endsAt` on the client's
/// enrolment, which is what the booking rules already check.
///
/// Setting or changing the date is deliberate: the picker does not default
/// to today plus 30, and a confirm step is required before save.
class PlanExpiryRow extends StatefulWidget {
  const PlanExpiryRow({
    super.key,
    required this.info,
    required this.plan,
    required this.onChanged,
    this.sessionsLeft,
  });
  final ClientInfo info;
  final MembershipPlan plan;

  /// Receives the full updated enrolment list after a successful save.
  final void Function(List<ClientPlanEnrollment> plans) onChanged;

  /// Remaining sessions, when the profile already knows the count.
  final int? sessionsLeft;

  @override
  State<PlanExpiryRow> createState() => _PlanExpiryRowState();
}

class _PlanExpiryRowState extends State<PlanExpiryRow> {
  bool _busy = false;

  ClientPlanEnrollment? get _enrolment {
    for (final e in widget.info.plans) {
      if (e.planId == widget.plan.id && e.status == "active") return e;
    }
    return null;
  }

  Future<void> _save(String? endsAt) async {
    setState(() => _busy = true);
    try {
      final existing = _enrolment;
      final List<ClientPlanEnrollment> next;
      if (existing != null) {
        next = [
          for (final e in widget.info.plans)
            if (identical(e, existing)) e.copyWith(endsAt: endsAt, clearEndsAt: endsAt == null) else e,
        ];
      } else {
        next = [
          ...widget.info.plans,
          ClientPlanEnrollment(
            planId: widget.plan.id,
            status: "active",
            startDate: isoTodayPacific(),
            termMonths: widget.plan.termMonths,
            endsAt: endsAt,
          ),
        ];
      }
      final stored = await SupabaseService.updateClientPlans(widget.info.id, next, expected: widget.info.plans, expectedJson: widget.info.plansJson);
      widget.onChanged(await SupabaseService.plansAfterCommittedSave(widget.info.id, stored));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              endsAt == null
                  ? "No end date. Access stays open."
                  : "Access ends ${packageEndDateLabel(endsAt)}.",
            ),
          ),
        );
      }
    } catch (e) {
      final conflict = e.toString().contains("plans were just updated") || e.toString().contains("Plans changed");
      if (conflict) {
        try {
          final fresh = await SupabaseService.loadClientById(widget.info.id);
          if (fresh != null) widget.onChanged(fresh.plans);
        } catch (_) {}
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(conflict ? plansConflictMessage : "Couldn't save the expiration date — try again."),
        ));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pick() async {
    final picked = await pickPackageEndDate(
      context,
      currentEndsAt: _enrolment?.endsAt,
      planName: widget.plan.name,
    );
    if (picked.cancelled) return;
    await _save(picked.endsAt);
  }

  @override
  Widget build(BuildContext context) {
    final ends = _enrolment?.endsAt;
    final hasEnd = (ends ?? "").trim().length >= 10;
    final left = widget.sessionsLeft;
    final summary = !hasEnd
        ? "No end date"
        : (left == null
            ? "Ends ${packageEndDateLabel(ends!)}"
            : packageEndsLine(endsAt: ends!, sessionsLeft: left));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text("ACCESS EXPIRES", style: TextStyle(fontSize: 10, color: AppColors.mute, letterSpacing: 1)),
        const SizedBox(height: 2),
        Text(
          summary,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: hasEnd ? AppColors.warning : AppColors.txt,
            height: 1.35,
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (hasEnd)
              OutlinedButton(
                onPressed: _busy ? null : _pick,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.txt,
                  side: BorderSide(color: AppColors.line),
                ),
                child: Text("No end date", style: TextStyle(color: AppColors.txt, fontWeight: FontWeight.w700)),
              ),
            OutlinedButton(
              key: const Key("plan-expiry-set-date"),
              onPressed: _busy ? null : _pick,
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.txt,
                side: BorderSide(color: AppColors.line),
              ),
              child: Text(hasEnd ? "Change" : "Set date", style: TextStyle(color: AppColors.txt, fontWeight: FontWeight.w700)),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          hasEnd
              ? "This end date was set on purpose. Change it only if you mean to."
              : "No calendar end. Set a date only when this access should stop on a chosen day.",
          style: TextStyle(fontSize: 11, color: AppColors.mute, height: 1.35),
        ),
      ],
    );
  }
}
