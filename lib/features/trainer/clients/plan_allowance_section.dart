import "package:flutter/material.dart";

import "../../../core/supabase/supabase_service.dart";
import "../../../core/theme/app_colors.dart";
import "../../../core/utils/date_utils.dart";
import "../../../core/utils/membership_entries.dart";
import "../../../core/utils/membership_rollover.dart";
import "../../../core/utils/plan_snapshot.dart";
import "../../../core/utils/membership_utils.dart";
import "../../../core/widgets/widgets.dart";
import "../../../data/models/booking.dart";
import "../../../data/models/client_info.dart";
import "../../../data/models/client_plan.dart";
import "../../../data/models/membership_plan.dart";
import "session_count_notes.dart";

/// Session count and rollover limit for each membership this client is on.
///
/// Both numbers are stored on that plan entry. Changing one membership
/// does not change another, and does not change any other client.
class PlanAllowances extends StatelessWidget {
  const PlanAllowances({
    super.key,
    required this.info,
    required this.plans,
    required this.bookings,
    required this.onChanged,
    this.showChangeNote = false,
  });

  final ClientInfo info;
  final List<MembershipPlan> plans;
  final List<Booking> bookings;
  final void Function(ClientInfo next) onChanged;
  final bool showChangeNote;

  @override
  Widget build(BuildContext context) {
    final board = membershipBoard(info, plans, bookings);
    final purchases = board.all.where((row) => row.plan.kind != PlanKind.program).toList();
    if (purchases.isEmpty) return const SizedBox.shrink();
    return Column(
      children: [
        for (final row in purchases)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: _PlanAllowanceCard(
              key: ValueKey(row.key),
              info: info,
              plan: row.plan,
              purchase: row,
              bookings: bookings,
              showChangeNote: showChangeNote,
              onChanged: onChanged,
            ),
          ),
      ],
    );
  }
}

class _PlanAllowanceCard extends StatefulWidget {
  const _PlanAllowanceCard({
    super.key,
    required this.info,
    required this.plan,
    required this.purchase,
    required this.bookings,
    required this.onChanged,
    this.showChangeNote = false,
  });

  final ClientInfo info;
  final MembershipPlan plan;
  final HeldMembership purchase;
  final List<Booking> bookings;
  final void Function(ClientInfo next) onChanged;
  final bool showChangeNote;

  @override
  State<_PlanAllowanceCard> createState() => _PlanAllowanceCardState();
}

class _PlanAllowanceCardState extends State<_PlanAllowanceCard> {
  late final TextEditingController _remaining;
  late final TextEditingController _rollover;
  late int _choice;
  bool _busy = false;
  String? _error;

  ClientPlanEnrollment? get _enrollment => widget.purchase.entry;

  int get _used => widget.purchase.countsKnown
      ? widget.purchase.used
      : sessionsUsedThisPeriod(widget.info, widget.plan, widget.bookings);

  String get _month => membershipOverrideStamp(widget.info, widget.plan);

  int get _rolled => rolloverSessionsFor(widget.info, widget.plan);

  int get _planRemaining {
    final base = (widget.plan.maxSessions ?? 0) + _rolled - _used;
    return base < 0 ? 0 : base;
  }

  @override
  void initState() {
    super.initState();
    final custom = _enrollment?.rolloverMaxOverride;
    _choice = custom == null ? 0 : 1;
    _rollover = TextEditingController(text: custom == null ? "" : "$custom");
    final set = sessionOverrideIsSet(widget.info, widget.plan, _month);
    final left = set ? (effectiveMaxSessions(widget.info, widget.plan) - _used) : null;
    _remaining = TextEditingController(text: left == null ? "" : "${left < 0 ? 0 : left}");
  }

  @override
  void dispose() {
    _remaining.dispose();
    _rollover.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (widget.plan.kind == PlanKind.package && !widget.purchase.countsKnown) {
      setState(() => _error = "Couldn't load your sessions");
      return;
    }
    final custom = _choice == 1;
    int? roll;
    if (custom) {
      final text = _rollover.text.trim();
      if (text.isEmpty) {
        setState(() => _error = "Enter how many unused sessions roll over, or switch back to the membership's limit. 0 means none.");
        return;
      }
      roll = int.tryParse(text) ?? 0;
    }
    final remainingText = _remaining.text.trim();
    final clearSessions = remainingText.isEmpty;
    final desired = int.tryParse(remainingText) ?? 0;
    final base = overrideBaseForRemaining(desiredRemaining: desired, used: _used, rollover: _rolled);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      var savedByRpc = false;
      if (widget.plan.kind == PlanKind.package) {
        final entryKey = widget.purchase.key;
        savedByRpc = await SupabaseService.setEntrySessionsRemaining(
          clientId: widget.info.id,
          entryKey: entryKey,
          remaining: clearSessions ? null : desired,
        );
      }
      final nextPlans = withPlanAllowance(
        widget.info.plans,
        planId: widget.plan.id,
        today: isoTodayPacific(),
        touchSessions: !savedByRpc,
        clearSessions: !savedByRpc && clearSessions,
        maxSessionsOverride: savedByRpc ? null : base,
        maxSessionsOverrideMonth: savedByRpc ? null : _month,
        entryId: widget.purchase.entry.entryId,
        entryKey: widget.purchase.key,
        touchRollover: true,
        clearRollover: !custom,
        rolloverMaxOverride: roll,
      );
      List<dynamic>? stored;
      if (!savedByRpc || widget.plan.kind != PlanKind.package) {
        stored = await SupabaseService.updateClientPlans(widget.info.id, nextPlans, expected: widget.info.plans, expectedJson: widget.info.plansJson);
      } else if (custom) {
        ClientInfo? freshClient;
        try {
          freshClient = await SupabaseService.loadClientById(widget.info.id);
        } catch (_) {}
        if (freshClient != null) {
          final rolled = withPlanAllowance(
            freshClient.plans,
            planId: widget.plan.id,
            today: isoTodayPacific(),
            touchSessions: false,
            touchRollover: true,
            clearRollover: !custom,
            rolloverMaxOverride: roll,
            entryId: _enrollment?.entryId,
          );
          stored = await SupabaseService.updateClientPlans(
            widget.info.id,
            rolled,
            expected: freshClient.plans,
            expectedJson: freshClient.plansJson,
          );
        }
      }
      if (widget.info.sessionCountOverride != null) {
        await SupabaseService.updateClientRow(widget.info.id, clearSessionCountOverride: true);
      }
      ClientInfo? fresh;
      try {
        fresh = await SupabaseService.loadClientById(widget.info.id);
      } catch (_) {}
      final kept = stored == null
          ? (fresh?.plans ?? widget.info.plans)
          : await SupabaseService.plansAfterCommittedSave(widget.info.id, stored);
      widget.onChanged(fresh ?? widget.info.copyWith(
        plans: kept,
        plansJson: stored,
        clearSessionCountOverride: true,
      ));
    } catch (error) {
      final conflict = error.toString().contains("plans were just updated") || error.toString().contains("Plans changed");
      if (conflict) {
        try {
          final fresh = await SupabaseService.loadClientById(widget.info.id);
          if (fresh != null) widget.onChanged(fresh);
        } catch (_) {}
      }
      if (mounted) {
        setState(() => _error = conflict
            ? plansConflictMessage
            : "Couldn't save — check your connection and try again.");
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cap = rolloverCap(widget.plan, null);
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            "${widget.plan.name} · ${widget.purchase.entry.startDate}".toUpperCase(),
            style: TextStyle(fontSize: 10, color: AppColors.mute, letterSpacing: 1, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 2),
          const Text(
            "This client only",
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          Text(
            "REMAINING SESSIONS",
            style: TextStyle(fontSize: 10, color: AppColors.mute, letterSpacing: 1),
          ),
          const SizedBox(height: 6),
          AppField(
            controller: _remaining,
            kind: FieldKind.integer,
            placeholder: "$_planRemaining",
          ),
          const SizedBox(height: 6),
          Text(
            "Blank uses this membership's count. A number here is only for ${widget.plan.name}, and only this month. It does not carry to another membership.",
            style: TextStyle(fontSize: 11, color: AppColors.mute, height: 1.4),
          ),
          if (widget.showChangeNote)
            LastSessionChangeNote(clientId: widget.info.id, planId: widget.plan.id),
          const SizedBox(height: 14),
          Text(
            "ROLLOVER LIMIT",
            style: TextStyle(fontSize: 10, color: AppColors.mute, letterSpacing: 1),
          ),
          const SizedBox(height: 6),
          SegmentedToggle(
            labels: const ["Plan limit", "This client"],
            index: _choice,
            onChanged: (i) => setState(() {
              _choice = i;
              _error = null;
            }),
          ),
          const SizedBox(height: 8),
          if (_choice == 1) ...[
            AppField(
              controller: _rollover,
              kind: FieldKind.integer,
              placeholder: "$cap",
            ),
            const SizedBox(height: 6),
            Text(
              "How many unused sessions roll over for ${widget.plan.name}. 0 means none. Other clients are not changed.",
              style: TextStyle(fontSize: 11, color: AppColors.mute, height: 1.4),
            ),
          ] else
            Text(
              cap == 0
                  ? "This membership rolls no unused sessions."
                  : "Rolls up to $cap unused session${cap == 1 ? "" : "s"}, the same as the membership.",
              style: TextStyle(fontSize: 11, color: AppColors.mute, height: 1.4),
            ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: AppColors.errorText, fontSize: 12)),
          ],
          const SizedBox(height: 12),
          BtnGold(
            onPressed: _busy ? null : _save,
            child: Text(_busy ? "Saving…" : "Save"),
          ),
        ],
      ),
    );
  }
}
