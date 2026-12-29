import "dart:async";

import "package:flutter/material.dart";
import "package:lucide_flutter/lucide_flutter.dart";

import "../../../core/motion/crisp_entrance.dart";
import "../../../core/motion/fluid_sheet.dart";
import "../../../core/motion/tactile_press.dart";
import "../../../core/theme/app_colors.dart";
import "../../../core/utils/weight_logging_prefs.dart";
import "../../../core/widgets/segmented_toggle.dart";

/// Gear beside the program name on the day-picker. Opens the local
/// weight-logging sheet.
class WeightLoggingGearButton extends StatelessWidget {
  const WeightLoggingGearButton({
    super.key,
    this.store,
    this.controlKey = const Key("weight-logging-settings"),
  });

  final WeightLoggingStore? store;
  final Key controlKey;

  @override
  Widget build(BuildContext context) {
    return TactilePress.button(
      child: IconButton(
        key: controlKey,
        tooltip: "Weight logging settings",
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
        onPressed: () => showWeightLoggingSettingsSheet(context, store: store),
        icon: Icon(LucideIcons.settings, size: 18, color: AppColors.txt),
      ),
    );
  }
}

Future<void> showWeightLoggingSettingsSheet(
  BuildContext context, {
  WeightLoggingStore? store,
}) {
  final prefsStore = store ?? WeightLoggingStore.instance;
  return showFluidSheet<void>(
    context: context,
    background: AppColors.card,
    builder: (sheetContext) {
      return WeightLoggingSettingsSheet(store: prefsStore);
    },
  );
}

class WeightLoggingSettingsSheet extends StatefulWidget {
  const WeightLoggingSettingsSheet({super.key, required this.store});

  final WeightLoggingStore store;

  @override
  State<WeightLoggingSettingsSheet> createState() =>
      _WeightLoggingSettingsSheetState();
}

class _WeightLoggingSettingsSheetState
    extends State<WeightLoggingSettingsSheet> {
  late final TextEditingController _ezBarCustom;
  final _ezBarFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onStore);
    widget.store.load();
    _ezBarCustom = TextEditingController(
      text: _ezBarFieldText(widget.store.prefs),
    );
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStore);
    _ezBarCustom.dispose();
    _ezBarFocus.dispose();
    super.dispose();
  }

  String _ezBarFieldText(WeightLoggingPrefs prefs) {
    if (prefs.unit == WeightUnit.kg) {
      return formatLoggedWeight(lbsToKg(prefs.ezBarWeightLb), unit: WeightUnit.kg);
    }
    return formatLoggedWeight(prefs.ezBarWeightLb);
  }

  void _syncEzBarField(WeightLoggingPrefs prefs) {
    if (_ezBarFocus.hasFocus) return;
    final shown = _ezBarFieldText(prefs);
    if (_ezBarCustom.text != shown) {
      _ezBarCustom.value = TextEditingValue(
        text: shown,
        selection: TextSelection.collapsed(offset: shown.length),
      );
    }
  }

  void _onStore() {
    if (!mounted) return;
    _syncEzBarField(widget.store.prefs);
    setState(() {});
  }

  Future<void> _save(WeightLoggingPrefs next) => widget.store.save(next);

  Future<void> _saveEzBarWeight(double lb, {bool rewriteField = false}) async {
    if (lb < 1 || lb > 80) return;
    await _save(widget.store.prefs.copyWith(ezBarWeightLb: lb));
    if (rewriteField) _syncEzBarField(widget.store.prefs);
  }

  void _onEzBarTyped(String raw, WeightLoggingPrefs prefs) {
    final parsed = double.tryParse(raw.trim());
    if (parsed == null) return;
    final lb = prefs.unit == WeightUnit.kg ? kgToLbs(parsed) : parsed;
    unawaited(_saveEzBarWeight(lb));
  }

  @override
  Widget build(BuildContext context) {
    final prefs = widget.store.prefs;
    final gold = AppColors.statusYellow;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      child: CrispEntrance(
        child: SingleChildScrollView(
          child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              "WEIGHT LOGGING",
              style: TextStyle(
                color: gold,
                fontWeight: FontWeight.w800,
                fontSize: 11,
                letterSpacing: 1.5,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              "Weight logging",
              style: TextStyle(
                color: AppColors.txt,
                fontWeight: FontWeight.w800,
                fontSize: 18,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              "Saved lifts stay total pounds and always display the same. These choices only change how you enter a new weight.",
              style: TextStyle(
                color: AppColors.mute,
                fontSize: 12,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 16),
            _ToggleBlock(
              label: "Weight",
              child: SegmentedToggle(
                key: const Key("weight-unit-toggle"),
                labels: const ["lbs", "kg"],
                index: prefs.unit == WeightUnit.kg ? 1 : 0,
                fontSize: 12,
                pillColor: AppColors.txt,
                activeLabelColor: AppColors.bg,
                inactiveLabelColor: AppColors.mute,
                trackColor: AppColors.bg,
                trackBorderColor: AppColors.line,
                onChanged: (i) => _save(
                  prefs.copyWith(unit: i == 1 ? WeightUnit.kg : WeightUnit.lbs),
                ),
              ),
            ),
            const SizedBox(height: 10),
            _ToggleBlock(
              label: "Barbell",
              child: SegmentedToggle(
                key: const Key("barbell-mode-toggle"),
                labels: const [
                  "Weight added to bar",
                  "Total weight including bar",
                ],
                index: prefs.barbell == BarbellLogMode.addedToBar ? 0 : 1,
                fontSize: 11,
                pillColor: AppColors.txt,
                activeLabelColor: AppColors.bg,
                inactiveLabelColor: AppColors.mute,
                trackColor: AppColors.bg,
                trackBorderColor: AppColors.line,
                onChanged: (i) => _save(
                  prefs.copyWith(
                    barbell: i == 0
                        ? BarbellLogMode.addedToBar
                        : BarbellLogMode.totalIncludingBar,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            _ToggleBlock(
              label: "Bar weight",
              child: Wrap(
                key: const Key("bar-weight-toggle"),
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final size in selectableBarWeightsLb)
                    ChoiceChip(
                      key: Key("bar-weight-${size.round()}"),
                      label: Text(barWeightChipLabel(size, unit: prefs.unit)),
                      selected: (prefs.barWeightLb - size).abs() < 0.01,
                      selectedColor: AppColors.gold.withValues(alpha: 0.16),
                      backgroundColor: AppColors.card,
                      side: BorderSide(color: AppColors.line),
                      labelStyle: TextStyle(
                        color: AppColors.txt,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                        fontFamily: "Inter",
                      ),
                      onSelected: (_) => _save(prefs.copyWith(barWeightLb: size)),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            _ToggleBlock(
              label: "EZ bar weight",
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    key: const Key("ez-bar-weight-toggle"),
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final size in selectableEzBarWeightsLb)
                        ChoiceChip(
                          key: Key("ez-bar-weight-${size.round()}"),
                          label: Text(barWeightChipLabel(size, unit: prefs.unit)),
                          selected: (prefs.ezBarWeightLb - size).abs() < 0.01,
                          selectedColor: AppColors.gold.withValues(alpha: 0.16),
                          backgroundColor: AppColors.card,
                          side: BorderSide(color: AppColors.line),
                          labelStyle: TextStyle(
                            color: AppColors.txt,
                            fontWeight: FontWeight.w700,
                            fontSize: 12,
                            fontFamily: "Inter",
                          ),
                          onSelected: (_) => _saveEzBarWeight(size, rewriteField: true),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    key: const Key("ez-bar-weight-custom"),
                    controller: _ezBarCustom,
                    focusNode: _ezBarFocus,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    style: TextStyle(
                      color: AppColors.txt,
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: prefs.unit == WeightUnit.kg
                          ? "Custom EZ bar (kg) · ${formatLoggedWeight(prefs.ezBarWeightLb)} lb"
                          : "Custom EZ bar (lb)",
                      helperText: prefs.unit == WeightUnit.kg
                          ? "Saved as pounds. ${formatLoggedWeight(lbsToKg(prefs.ezBarWeightLb), unit: WeightUnit.kg)} kg is ${formatLoggedWeight(prefs.ezBarWeightLb)} lb."
                          : "${formatLoggedWeight(prefs.ezBarWeightLb)} lb · ${formatLoggedWeight(lbsToKg(prefs.ezBarWeightLb), unit: WeightUnit.kg)} kg",
                      helperStyle: TextStyle(color: AppColors.mute, fontSize: 11),
                      labelStyle: TextStyle(color: AppColors.mute, fontSize: 12),
                      filled: true,
                      fillColor: AppColors.card,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: AppColors.line),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: AppColors.line),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: AppColors.gold),
                      ),
                    ),
                    onChanged: (raw) => _onEzBarTyped(raw, prefs),
                    onEditingComplete: () {
                      _ezBarFocus.unfocus();
                      _syncEzBarField(widget.store.prefs);
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            _ToggleBlock(
              label: "Bilateral Dumbbells",
              child: SegmentedToggle(
                key: const Key("dumbbell-mode-toggle"),
                labels: const ["Per dumbbell", "Total weight"],
                index: prefs.dumbbell == DumbbellLogMode.perDumbbell ? 0 : 1,
                fontSize: 12,
                pillColor: AppColors.txt,
                activeLabelColor: AppColors.bg,
                inactiveLabelColor: AppColors.mute,
                trackColor: AppColors.bg,
                trackBorderColor: AppColors.line,
                onChanged: (i) => _save(
                  prefs.copyWith(
                    dumbbell: i == 0
                        ? DumbbellLogMode.perDumbbell
                        : DumbbellLogMode.totalWeight,
                  ),
                ),
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}

class _ToggleBlock extends StatelessWidget {
  const _ToggleBlock({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border.all(color: AppColors.line),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            label,
            style: TextStyle(
              color: AppColors.txt,
              fontWeight: FontWeight.w700,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }
}
