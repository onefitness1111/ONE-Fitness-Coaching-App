import "package:flutter/material.dart";

import "../motion/morph_clip.dart";
import "../motion/morph_origin.dart";
import "../motion/motion.dart";
import "../theme/app_colors.dart";
import "../web/portal_motion.dart";

/// Lazy, kept-alive bottom tabs.
///
/// Each tab is built the first time it is opened and then stays mounted, so
/// returning to it is an index change with no reload. Unvisited tabs stay
/// empty placeholders. Every kept child sits in a [RepaintBoundary] so an
/// idle tab does not repaint while another one is on screen.
///
/// A card that opens another kept tab still morphs. A bottom-bar tap never
/// does: those switches stay an instant index change, even if a previous
/// card visit left a return rect armed.
class KeptTabStack extends StatefulWidget {
  const KeptTabStack({
    super.key,
    required this.mode,
    required this.tabIds,
    required this.tabBuilder,
    required this.other,
    this.focusTransition = false,
  });

  final String mode;
  final List<String> tabIds;
  final Widget Function(String id) tabBuilder;
  final Widget other;

  /// Wide portal: blur-to-sharp instead of an instant tab cut.
  final bool focusTransition;

  @override
  State<KeptTabStack> createState() => _KeptTabStackState();
}

class _KeptTabStackState extends State<KeptTabStack> with TickerProviderStateMixin {
  final Map<String, GlobalKey> _tabKeys = {};
  final Set<String> _visited = {};
  late final AnimationController _morph = AnimationController(vsync: this, duration: motionMorph, value: 1);
  late final AnimationController _focus = AnimationController(vsync: this, duration: portalFocusDuration, value: 1);
  String? _fromMode;
  String? _toMode;
  MorphOrigin? _origin;
  bool _shrinking = false;
  bool _focusing = false;
  String? _focusFrom;
  int _generation = 0;

  GlobalKey _tabKey(String id) => _tabKeys.putIfAbsent(id, GlobalKey.new);

  @override
  void initState() {
    super.initState();
    _visited.add(widget.mode);
  }

  @override
  void dispose() {
    _morph.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant KeptTabStack old) {
    super.didUpdateWidget(old);
    _visited.add(widget.mode);
    if (old.mode == widget.mode) return;
    final kept = widget.tabIds.toSet();
    final bothKept = kept.contains(old.mode) && kept.contains(widget.mode);
    if (widget.focusTransition) {
      MorphFlights.takeTabSwitch();
      MorphFlights.takeArmed();
      MorphFlights.forget(old.mode);
      MorphFlights.forgetAllReturns();
      if (!bothKept) MorphFlights.handoff(old.mode);
      final reduce = MediaQuery.disableAnimationsOf(context);
      final otherToOther = !kept.contains(old.mode) && !kept.contains(widget.mode);
      if (reduce || otherToOther) {
        _endMorph();
        _endFocus();
        return;
      }
      _playFocus(from: old.mode);
      return;
    }
    if (!bothKept) {
      MorphFlights.handoff(old.mode);
      _endMorph();
      return;
    }
    final tabSwitch = MorphFlights.takeTabSwitch();
    if (tabSwitch) {
      MorphFlights.takeArmed();
      MorphFlights.forget(old.mode);
      MorphFlights.forgetAllReturns();
      _endMorph();
      return;
    }
    final reduce = MediaQuery.disableAnimationsOf(context);
    final armed = reduce ? null : MorphFlights.takeArmed();
    final back = reduce ? null : MorphFlights.matchReturn(from: old.mode, to: widget.mode);
    if (armed != null) {
      MorphFlights.forget(old.mode);
      MorphFlights.remember(widget.mode, armed, from: old.mode);
      _play(from: old.mode, to: widget.mode, origin: armed, shrinking: false);
      return;
    }
    if (back != null) {
      MorphFlights.forget(old.mode);
      _play(from: old.mode, to: widget.mode, origin: back, shrinking: true);
      return;
    }
    MorphFlights.forget(old.mode);
    _endMorph();
  }

  void _play({
    required String from,
    required String to,
    required MorphOrigin origin,
    required bool shrinking,
  }) {
    final generation = ++_generation;
    setState(() {
      _fromMode = from;
      _toMode = to;
      _origin = origin;
      _shrinking = shrinking;
    });
    _morph.forward(from: 0).whenComplete(() {
      if (!mounted || generation != _generation) return;
      setState(_endMorph);
    });
  }

  void _playFocus({required String from}) {
    final generation = ++_generation;
    setState(() {
      _endMorph();
      _focusing = true;
      _focusFrom = from;
    });
    _focus.forward(from: 0).whenComplete(() {
      if (!mounted || generation != _generation) return;
      setState(_endFocus);
    });
  }

  void _endMorph() {
    _fromMode = null;
    _toMode = null;
    _origin = null;
    _shrinking = false;
  }

  void _endFocus() {
    _focusing = false;
    _focusFrom = null;
  }

  Widget _tab(String id, {required String? moving}) {
    if (id == moving) return const SizedBox.expand();
    if (!_visited.contains(id) || !widget.tabIds.contains(id)) {
      return const SizedBox.expand();
    }
    return RepaintBoundary(
      child: KeyedSubtree(key: _tabKey(id), child: widget.tabBuilder(id)),
    );
  }

  Widget _keptOrOther(String id) {
    if (widget.tabIds.contains(id) && _visited.contains(id)) {
      return _tab(id, moving: null);
    }
    if (id == widget.mode) return widget.other;
    return const SizedBox.expand();
  }

  @override
  Widget build(BuildContext context) {
    _visited.add(widget.mode);
    final keys = widget.tabIds;
    final moving = _origin == null ? null : (_shrinking ? _fromMode : _toMode);
    final underneath = _origin == null ? null : (_shrinking ? _toMode : _fromMode);
    final shown = underneath ?? widget.mode;
    final index = keys.indexOf(shown);
    final onTab = keys.contains(widget.mode);
    return AnimatedBuilder(
      animation: Listenable.merge([_morph, _focus]),
      builder: (context, _) {
        if (_focusing && _focusFrom != null) {
          final t = portalFocusCurve.transform(_focus.value);
          final from = _focusFrom!;
          final outgoing = _keptOrOther(from);
          final incoming = onTab ? _tab(widget.mode, moving: null) : widget.other;
          return Stack(
            fit: StackFit.expand,
            children: [
              Offstage(
                offstage: true,
                child: IndexedStack(
                  index: 0,
                  sizing: StackFit.expand,
                  children: [
                    for (final k in keys)
                      _tab(k, moving: k == from || k == widget.mode ? k : null),
                  ],
                ),
              ),
              IgnorePointer(
                child: portalFocusPaint(
                  opacity: 1 - t,
                  sigma: 0,
                  child: outgoing,
                ),
              ),
              portalFocusPaint(
                opacity: t,
                sigma: portalFocusBlur * (1 - t),
                child: incoming,
              ),
            ],
          );
        }
        final curved = motionCrispCurve.transform(_morph.value);
        return Stack(
          fit: StackFit.expand,
          children: [
            Offstage(
              offstage: !onTab && moving == null,
              child: IndexedStack(
                index: index < 0 ? 0 : index,
                sizing: StackFit.expand,
                children: [
                  for (final k in keys) _tab(k, moving: moving),
                ],
              ),
            ),
            if (!onTab && moving == null) Positioned.fill(child: widget.other),
            if (moving != null && _origin != null && keys.contains(moving) && _visited.contains(moving))
              Positioned.fill(
                child: MorphingClip(
                  t: _shrinking ? 1 - curved : curved,
                  origin: _origin!,
                  background: AppColors.bg,
                  child: RepaintBoundary(
                    child: KeyedSubtree(key: _tabKey(moving), child: widget.tabBuilder(moving)),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
