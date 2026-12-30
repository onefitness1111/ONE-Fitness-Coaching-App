import "package:flutter/material.dart";
import "package:lucide_flutter/lucide_flutter.dart";

import "../../../core/programs/program_adjust.dart";
import "../../../core/theme/app_colors.dart";
import "../../../core/widgets/widgets.dart";
import "../../../data/models/meal_def.dart";
import "../../../data/models/nutrition_plan.dart";
import "../../../data/models/program_day.dart";
import "../../../core/supabase/supabase_service.dart";

typedef WorkoutAdjustCall = Future<Map<String, dynamic>> Function({
  required String clientId,
  required String instruction,
  required Map<String, dynamic> program,
});

typedef NutritionAdjustCall = Future<Map<String, dynamic>> Function({
  required String clientId,
  required String instruction,
  required Map<String, dynamic> plan,
  required List<Map<String, dynamic>> mealCatalog,
});

WorkoutAdjustCall workoutAdjustCall = ({
  required String clientId,
  required String instruction,
  required Map<String, dynamic> program,
}) =>
    SupabaseService.adjustAiWorkoutProgram(clientId: clientId, instruction: instruction, program: program);

NutritionAdjustCall nutritionAdjustCall = ({
  required String clientId,
  required String instruction,
  required Map<String, dynamic> plan,
  required List<Map<String, dynamic>> mealCatalog,
}) =>
    SupabaseService.adjustAiNutritionProgram(
      clientId: clientId,
      instruction: instruction,
      plan: plan,
      mealCatalog: mealCatalog,
    );

const workoutAdjustSuggestions = [
  "Shorten every day to 45 minutes",
  "Add supersets to Day 1",
  "Add a day for lower body",
  "Swap machines for dumbbells",
];

const nutritionAdjustSuggestions = [
  "Add fiber to lunch",
  "Simpler snacks",
  "Vegetarian dinner",
  "Lower rest-day carbs",
];

/// Owner-only entry under the program name, or above Training Day Targets.
class AdjustWithAiEntry extends StatelessWidget {
  const AdjustWithAiEntry({
    super.key,
    required this.onTap,
    this.subtitle = "Tell AI what to change in this program",
  });

  final VoidCallback onTap;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: AppCard(
        margin: EdgeInsets.zero,
        onTap: onTap,
        child: Row(
          children: [
            Icon(LucideIcons.sparkles, size: 16, color: AppColors.gold),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text("Adjust with AI", style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                  const SizedBox(height: 2),
                  Text(subtitle, style: TextStyle(fontSize: 12, color: AppColors.mute)),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                border: Border.all(color: AppColors.goldDim),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(LucideIcons.lock, size: 11, color: AppColors.mute),
                  const SizedBox(width: 4),
                  Text("Owner only", style: TextStyle(fontSize: 11, color: AppColors.mute)),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(LucideIcons.chevronRight, size: 16, color: AppColors.mute),
          ],
        ),
      ),
    );
  }
}

class AdjustUndoBanner extends StatelessWidget {
  const AdjustUndoBanner({super.key, required this.onUndo});

  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.gold.withValues(alpha: 0.08),
          border: Border.all(color: AppColors.goldDim),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                "Changes applied. You can undo this adjustment.",
                style: TextStyle(fontSize: 12, color: AppColors.txt, height: 1.4),
              ),
            ),
            TextButton(onPressed: onUndo, child: const Text("Undo")),
          ],
        ),
      ),
    );
  }
}

Future<WorkoutAdjustPreview?> openWorkoutAdjustFlow({
  required BuildContext context,
  required String clientId,
  required String programName,
  required String clientName,
  required List<ProgramDay> days,
  required String fingerprint,
  String? status,
  String? source,
}) {
  return pushFluid<WorkoutAdjustPreview>(
    context,
    (_) => _WorkoutAdjustFlow(
      clientId: clientId,
      programName: programName,
      clientName: clientName,
      days: days,
      fingerprint: fingerprint,
      status: status,
      source: source,
    ),
  );
}

Future<NutritionAdjustPreview?> openNutritionAdjustFlow({
  required BuildContext context,
  required String clientId,
  required String clientName,
  required NutritionPlan plan,
  required String fingerprint,
  required List<MealDef> meals,
}) {
  return pushFluid<NutritionAdjustPreview>(
    context,
    (_) => _NutritionAdjustFlow(
      clientId: clientId,
      clientName: clientName,
      plan: plan,
      fingerprint: fingerprint,
      meals: meals,
    ),
  );
}

class _WorkoutAdjustFlow extends StatefulWidget {
  const _WorkoutAdjustFlow({
    required this.clientId,
    required this.programName,
    required this.clientName,
    required this.days,
    required this.fingerprint,
    this.status,
    this.source,
  });

  final String clientId;
  final String programName;
  final String clientName;
  final List<ProgramDay> days;
  final String fingerprint;
  final String? status;
  final String? source;

  @override
  State<_WorkoutAdjustFlow> createState() => _WorkoutAdjustFlowState();
}

class _WorkoutAdjustFlowState extends State<_WorkoutAdjustFlow> {
  final _instruction = TextEditingController();
  late List<ProgramDay> _baseDays = widget.days;
  WorkoutAdjustPreview? _preview;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _instruction.dispose();
    super.dispose();
  }

  Future<void> _previewChanges() async {
    final text = _instruction.text.trim();
    if (text.isEmpty) {
      setState(() => _error = "Say what you want changed.");
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await workoutAdjustCall(
        clientId: widget.clientId,
        instruction: text,
        program: {
          "name": widget.programName,
          "status": widget.status,
          "source": widget.source,
          "programDays": [for (final day in _baseDays) SupabaseService.programDayJson(day)],
        },
      );
      final preview = workoutAdjustPreviewFromMap(res, fallbackDays: _baseDays);
      if (!mounted) return;
      if (!preview.ok) {
        setState(() {
          _busy = false;
          _error = preview.clarification ?? preview.refusals.join(" ") ;
          if (_error!.trim().isEmpty) _error = "That request needs a bit more detail. Nothing was changed.";
        });
        return;
      }
      setState(() {
        _preview = preview;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = adjustErrorText(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_preview != null) {
      return _ReviewScaffold(
        title: "Review changes",
        subtitle: "${widget.programName} · ${widget.clientName}",
        instruction: _instruction.text.trim(),
        review: _preview!.review,
        warnings: _preview!.warnings,
        refusals: _preview!.refusals,
        clarification: _preview!.clarification,
        unchangedLine: _preview!.review.unchanged.isEmpty
            ? null
            : "${_preview!.review.unchanged.join(", ")} ${_preview!.review.unchanged.length == 1 ? "is" : "are"} unchanged.",
        footnote: widget.status == "draft"
            ? "Applies to the draft only. You can undo after applying."
            : "Applies to this program only after you review. You can undo after applying.",
        onApply: () => Navigator.of(context).pop(_preview),
        onKeepAdjusting: () {
          setState(() {
            _baseDays = _preview!.days;
            _preview = null;
            _instruction.clear();
          });
        },
        onDiscard: () => Navigator.of(context).pop(),
      );
    }
    return _InstructionScaffold(
      programLine: "${widget.programName} · ${widget.clientName}",
      hint: "Name any days, exercises, workout structure or session length.",
      suggestions: workoutAdjustSuggestions,
      controller: _instruction,
      busy: _busy,
      error: _error,
      onPreview: _previewChanges,
      onCancel: () => Navigator.of(context).pop(),
    );
  }
}

class _NutritionAdjustFlow extends StatefulWidget {
  const _NutritionAdjustFlow({
    required this.clientId,
    required this.clientName,
    required this.plan,
    required this.fingerprint,
    required this.meals,
  });

  final String clientId;
  final String clientName;
  final NutritionPlan plan;
  final String fingerprint;
  final List<MealDef> meals;

  @override
  State<_NutritionAdjustFlow> createState() => _NutritionAdjustFlowState();
}

class _NutritionAdjustFlowState extends State<_NutritionAdjustFlow> {
  final _instruction = TextEditingController();
  late NutritionPlan _basePlan = widget.plan;
  NutritionAdjustPreview? _preview;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _instruction.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> get _catalog => [
        for (final meal in widget.meals)
          {
            "id": meal.id,
            "name": meal.name,
            "mealType": meal.mealType,
            "calories": meal.calories,
            "protein": meal.protein,
            "carbs": meal.carbs,
            "fats": meal.fats,
            "ingredients": [for (final ing in meal.ingredients) ing.toJson()],
            "dietTags": meal.dietTags,
          },
      ];

  Future<void> _previewChanges() async {
    final text = _instruction.text.trim();
    if (text.isEmpty) {
      setState(() => _error = "Say what you want changed.");
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await nutritionAdjustCall(
        clientId: widget.clientId,
        instruction: text,
        plan: SupabaseService.nutritionPlanJson(_basePlan),
        mealCatalog: _catalog,
      );
      final preview = nutritionAdjustPreviewFromMap(res, fallback: _basePlan);
      if (!mounted) return;
      if (!preview.ok) {
        setState(() {
          _busy = false;
          _error = preview.clarification ?? preview.refusals.join(" ");
          if (_error!.trim().isEmpty) _error = "That request needs a bit more detail. Nothing was changed.";
        });
        return;
      }
      setState(() {
        _preview = preview;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = adjustErrorText(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_preview != null) {
      return _ReviewScaffold(
        title: "Review changes",
        subtitle: "Nutrition program · ${widget.clientName}",
        instruction: _instruction.text.trim(),
        review: _preview!.review,
        warnings: _preview!.warnings,
        refusals: _preview!.refusals,
        clarification: _preview!.clarification,
        unchangedLine: _preview!.review.unchanged.isEmpty
            ? null
            : "${_preview!.review.unchanged.join(" and ")} are unchanged.",
        footnote: "You can undo these changes after applying.",
        onApply: () => Navigator.of(context).pop(_preview),
        onKeepAdjusting: () {
          setState(() {
            _basePlan = _preview!.plan.copyWith(
              tips: widget.plan.tips,
              updateTips: true,
              extraGroceryItems: widget.plan.extraGroceryItems,
              attachments: widget.plan.attachments,
            );
            _preview = null;
            _instruction.clear();
          });
        },
        onDiscard: () => Navigator.of(context).pop(),
      );
    }
    return _InstructionScaffold(
      programLine: "Nutrition program · ${widget.clientName}",
      hint: "Mention any macros, meals, ingredients, or days.",
      suggestions: nutritionAdjustSuggestions,
      controller: _instruction,
      busy: _busy,
      error: _error,
      onPreview: _previewChanges,
      onCancel: () => Navigator.of(context).pop(),
    );
  }
}

class _InstructionScaffold extends StatelessWidget {
  const _InstructionScaffold({
    required this.programLine,
    required this.hint,
    required this.suggestions,
    required this.controller,
    required this.busy,
    required this.onPreview,
    required this.onCancel,
    this.error,
  });

  final String programLine;
  final String hint;
  final List<String> suggestions;
  final TextEditingController controller;
  final bool busy;
  final String? error;
  final VoidCallback onPreview;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(LucideIcons.sparkles, size: 16, color: AppColors.gold),
                  const SizedBox(width: 8),
                  const Expanded(child: Text("Adjust with AI", style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18))),
                  IconButton(onPressed: onCancel, icon: Icon(LucideIcons.x, color: AppColors.txt)),
                ],
              ),
              Expanded(
                child: ListView(
                  children: [
                    Text(programLine, style: TextStyle(fontSize: 12, color: AppColors.mute)),
                    const SizedBox(height: 16),
                    const Text("What would you like to change?", style: TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 8),
                    AppField(
                      key: const Key("adjust-instruction"),
                      kind: FieldKind.multiline,
                      controller: controller,
                      minLines: 4,
                      maxLines: 6,
                      placeholder: hint,
                    ),
                    const SizedBox(height: 8),
                    Text(hint, style: TextStyle(fontSize: 12, color: AppColors.mute)),
                    const SizedBox(height: 16),
                    Text("Or try a suggestion", style: TextStyle(fontSize: 12, color: AppColors.mute)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final suggestion in suggestions)
                          ActionChip(
                            backgroundColor: AppColors.card,
                            side: BorderSide(color: AppColors.line),
                            label: Text("+ $suggestion", style: TextStyle(color: AppColors.txt, fontSize: 12, fontFamily: "Inter")),
                            onPressed: busy
                                ? null
                                : () {
                                    controller.text = suggestion;
                                    controller.selection = TextSelection.collapsed(offset: suggestion.length);
                                  },
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        border: Border.all(color: AppColors.line),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        "Only what you ask for will change, within your programming rules and this client's intake and safety limits. You'll review everything first.",
                        style: TextStyle(fontSize: 12, color: AppColors.mute, height: 1.45),
                      ),
                    ),
                    if (error != null) ...[
                      const SizedBox(height: 12),
                      Text(error!, style: TextStyle(fontSize: 12, color: AppColors.statusYellow, height: 1.4)),
                    ],
                  ],
                ),
              ),
              BtnGold(
                full: true,
                onPressed: busy ? null : onPreview,
                child: Text(busy ? "Previewing…" : "Preview changes"),
              ),
              const SizedBox(height: 8),
              Center(
                child: TextButton(onPressed: busy ? null : onCancel, child: const Text("Cancel")),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReviewScaffold extends StatelessWidget {
  const _ReviewScaffold({
    required this.title,
    required this.subtitle,
    required this.instruction,
    required this.review,
    required this.warnings,
    required this.refusals,
    required this.onApply,
    required this.onKeepAdjusting,
    required this.onDiscard,
    this.clarification,
    this.unchangedLine,
    this.footnote,
  });

  final String title;
  final String subtitle;
  final String instruction;
  final AdjustReview review;
  final List<String> warnings;
  final List<String> refusals;
  final String? clarification;
  final String? unchangedLine;
  final String? footnote;
  final VoidCallback onApply;
  final VoidCallback onKeepAdjusting;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 22)),
                        const SizedBox(height: 4),
                        Text(subtitle, style: TextStyle(fontSize: 12, color: AppColors.mute)),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      border: Border.all(color: AppColors.goldDim),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      children: [
                        Icon(LucideIcons.lock, size: 11, color: AppColors.mute),
                        const SizedBox(width: 4),
                        Text("Owner only", style: TextStyle(fontSize: 11, color: AppColors.mute)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 18),
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.card,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.line),
                    ),
                    child: Text('"$instruction"', style: TextStyle(fontSize: 13, color: AppColors.txt, height: 1.4)),
                  ),
                  const SizedBox(height: 12),
                  for (final row in review.changed) ...[
                    _ReviewCard(row: row),
                    const SizedBox(height: 10),
                  ],
                  if (unchangedLine != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(LucideIcons.check, size: 14, color: AppColors.mute),
                          const SizedBox(width: 6),
                          Expanded(child: Text(unchangedLine!, style: TextStyle(fontSize: 12, color: AppColors.mute))),
                        ],
                      ),
                    ),
                  if (footnote != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(LucideIcons.rotateCcw, size: 14, color: AppColors.mute),
                          const SizedBox(width: 6),
                          Expanded(child: Text(footnote!, style: TextStyle(fontSize: 12, color: AppColors.mute))),
                        ],
                      ),
                    ),
                  for (final warning in warnings)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(warning, style: TextStyle(fontSize: 12, color: AppColors.statusYellow, height: 1.4)),
                    ),
                  for (final refusal in refusals)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(refusal, style: TextStyle(fontSize: 12, color: AppColors.statusYellow, height: 1.4)),
                    ),
                  if (clarification != null && clarification!.trim().isNotEmpty)
                    Text(clarification!, style: TextStyle(fontSize: 12, color: AppColors.statusYellow, height: 1.4)),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
              child: Column(
                children: [
                  BtnGold(full: true, onPressed: onApply, child: const Text("Apply changes")),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: BtnGhost(onPressed: onKeepAdjusting, child: const Text("Keep adjusting"))),
                      const SizedBox(width: 8),
                      Expanded(child: BtnGhost(onPressed: onDiscard, child: const Text("Discard"))),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ReviewCard extends StatelessWidget {
  const _ReviewCard({required this.row});

  final AdjustReviewRow row;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(row.title, style: const TextStyle(fontWeight: FontWeight.w700))),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  border: Border.all(color: AppColors.goldDim),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(row.badge, style: TextStyle(fontSize: 11, color: AppColors.gold)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _ReviewCol(label: "BEFORE", lines: row.before, emphasize: false)),
              const SizedBox(width: 12),
              Expanded(child: _ReviewCol(label: "AFTER", lines: row.after, emphasize: true)),
            ],
          ),
        ],
      ),
    );
  }
}

class _ReviewCol extends StatelessWidget {
  const _ReviewCol({required this.label, required this.lines, required this.emphasize});

  final String label;
  final List<String> lines;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 10, letterSpacing: 1.1, color: emphasize ? AppColors.gold : AppColors.mute, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        for (final line in lines)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(line, style: TextStyle(fontSize: 12, color: emphasize ? AppColors.txt : AppColors.mute, height: 1.35)),
          ),
      ],
    );
  }
}
