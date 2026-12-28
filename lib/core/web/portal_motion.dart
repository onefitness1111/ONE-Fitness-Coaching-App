import "dart:async";
import "dart:ui" show ImageFilter;

import "package:flutter/material.dart";

import "../motion/motion.dart";
import "../theme/app_colors.dart";
import "portal_layout.dart";

/// Desktop portal focus-in. Incoming views ease from a soft blur to sharp.
const portalFocusDuration = Duration(milliseconds: 420);
const portalFocusCurve = Curves.easeOutCubic;
const portalFocusBlur = 12.0;

/// Sidebar pill glide. Smooth decelerating curve, no bounce.
const portalSidebarGlide = Duration(milliseconds: 380);
const portalSidebarCurve = Curves.easeOutCubic;

/// Card entrance on a wide portal page.
const portalStaggerDuration = Duration(milliseconds: 380);
const portalStaggerStep = Duration(milliseconds: 42);
const portalStaggerCap = Duration(milliseconds: 168);
const portalStaggerOffset = 10.0;

/// Metric bars, rings, and charts filling in from baseline.
const portalMeterDuration = Duration(milliseconds: 460);

/// Hover lift on interactive desktop cards.
const portalHoverDuration = Duration(milliseconds: 180);
const portalHoverLift = 3.0;

/// Wide website chrome with motion allowed. Phone layouts stay unchanged.
bool portalMotionActive(BuildContext context) =>
    portalIsWide(context) && !reduceMotionOf(context);

/// Drops the blur layer once sigma is effectively zero so Flutter Web
/// does not keep an [ImageFilter] mounted after the view is sharp.
Widget portalFocusPaint({
  required Widget child,
  required double opacity,
  required double sigma,
}) {
  Widget painted = child;
  if (sigma > 0.05) {
    painted = ImageFiltered(
      imageFilter: ImageFilter.blur(
        sigmaX: sigma,
        sigmaY: sigma,
        tileMode: TileMode.decal,
      ),
      child: painted,
    );
  }
  final faded = opacity.clamp(0.0, 1.0);
  if (faded < 0.999) {
    painted = Opacity(opacity: faded, child: painted);
  }
  return painted;
}

/// One-shot blur-to-sharp entrance for the first desktop section paint.
class PortalFocusIn extends StatefulWidget {
  const PortalFocusIn({super.key, required this.child, this.enabled = true});

  final Widget child;
  final bool enabled;

  @override
  State<PortalFocusIn> createState() => _PortalFocusInState();
}

class _PortalFocusInState extends State<PortalFocusIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: portalFocusDuration,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (!widget.enabled || reduceMotionOf(context)) {
      _controller.value = 1;
      return;
    }
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || reduceMotionOf(context)) return widget.child;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final t = portalFocusCurve.transform(_controller.value);
        if (t >= 1) return child!;
        return portalFocusPaint(
          opacity: t,
          sigma: portalFocusBlur * (1 - t),
          child: child!,
        );
      },
      child: widget.child,
    );
  }
}

/// Cross-fade + blur-to-sharp when [screenKey] changes.
///
/// Used by the desktop portal. Phone shells keep [AnimatedScreenSwitcher].
class PortalFocusSwitcher extends StatefulWidget {
  const PortalFocusSwitcher({
    super.key,
    required this.screenKey,
    required this.child,
    this.enabled = true,
  });

  final Object screenKey;
  final Widget child;
  final bool enabled;

  @override
  State<PortalFocusSwitcher> createState() => _PortalFocusSwitcherState();
}

class _PortalFocusSwitcherState extends State<PortalFocusSwitcher>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: portalFocusDuration,
    value: 1,
  );
  final Map<Object, GlobalKey> _keys = {};
  late Object _currentId = widget.screenKey;
  Object? _previousId;
  Widget? _previousChild;
  bool _entered = false;

  GlobalKey _keyFor(Object id) => _keys.putIfAbsent(id, GlobalKey.new);

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed &&
          _previousChild != null &&
          mounted) {
        setState(() {
          _previousChild = null;
          _previousId = null;
        });
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_entered) return;
    _entered = true;
    if (!widget.enabled || reduceMotionOf(context)) return;
    _controller.forward(from: 0);
  }

  @override
  void didUpdateWidget(covariant PortalFocusSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.screenKey == _currentId) return;
    final reduce = !widget.enabled || reduceMotionOf(context);
    _previousId = _currentId;
    _previousChild = oldWidget.child;
    _currentId = widget.screenKey;
    if (reduce) {
      _previousChild = null;
      _previousId = null;
      _controller.value = 1;
      return;
    }
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final current = KeyedSubtree(key: _keyFor(_currentId), child: widget.child);
    final previous = _previousChild == null || _previousId == null
        ? null
        : KeyedSubtree(key: _keyFor(_previousId!), child: _previousChild!);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final raw = _controller.value;
        if (raw >= 1) return current;
        final t = portalFocusCurve.transform(raw);
        final incoming = portalFocusPaint(
          opacity: t,
          sigma: portalFocusBlur * (1 - t),
          child: current,
        );
        if (previous == null) return incoming;
        return Stack(
          fit: StackFit.expand,
          children: [
            IgnorePointer(
              child: portalFocusPaint(
                opacity: 1 - t,
                sigma: 0,
                child: previous,
              ),
            ),
            incoming,
          ],
        );
      },
    );
  }
}

/// Staggered fade + short upward slide. Transform keeps layout stable.
class PortalStagger extends StatefulWidget {
  const PortalStagger({
    super.key,
    required this.child,
    this.index = 0,
    this.enabled = true,
  });

  final Widget child;
  final int index;
  final bool enabled;

  @override
  State<PortalStagger> createState() => _PortalStaggerState();
}

class _PortalStaggerState extends State<PortalStagger>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  Timer? _wait;
  bool _started = false;

  Duration get _delay {
    final ms = (widget.index * portalStaggerStep.inMilliseconds)
        .clamp(0, portalStaggerCap.inMilliseconds);
    return Duration(milliseconds: ms);
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: portalStaggerDuration);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (!widget.enabled || reduceMotionOf(context)) {
      _controller?.value = 1;
      return;
    }
    final delay = _delay;
    if (delay == Duration.zero) {
      _controller?.forward();
      return;
    }
    _wait = Timer(delay, () {
      if (!mounted) return;
      _controller?.forward();
    });
  }

  @override
  void dispose() {
    _wait?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || reduceMotionOf(context)) return widget.child;
    final controller = _controller;
    if (controller == null) return widget.child;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        final t = portalFocusCurve.transform(controller.value);
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, portalStaggerOffset * (1 - t)),
            child: child,
          ),
        );
      },
      child: widget.child,
    );
  }
}

/// Subtle hover lift and brighter edge for interactive desktop cards.
class PortalHoverLift extends StatefulWidget {
  const PortalHoverLift({
    super.key,
    required this.child,
    this.enabled = true,
    this.borderRadius,
  });

  final Widget child;
  final bool enabled;
  final BorderRadius? borderRadius;

  @override
  State<PortalHoverLift> createState() => _PortalHoverLiftState();
}

class _PortalHoverLiftState extends State<PortalHoverLift> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || !portalIsWide(context)) return widget.child;
    final reduce = reduceMotionOf(context);
    final lifted = _hover && !reduce;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedSlide(
        duration: reduce ? Duration.zero : portalHoverDuration,
        curve: portalFocusCurve,
        offset: lifted ? const Offset(0, -0.012) : Offset.zero,
        child: Stack(
          children: [
            widget.child,
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedOpacity(
                  duration: reduce ? Duration.zero : portalHoverDuration,
                  opacity: _hover ? 1 : 0,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: widget.borderRadius,
                      border: Border.all(color: AppColors.goldDim),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Determinate bar that fills from zero on a wide portal, then follows [value].
class PortalMeterBar extends StatefulWidget {
  const PortalMeterBar({
    super.key,
    required this.value,
    this.minHeight = 4,
    this.backgroundColor,
    this.color,
    this.valueColor,
  });

  final double? value;
  final double minHeight;
  final Color? backgroundColor;
  final Color? color;
  final Animation<Color?>? valueColor;

  @override
  State<PortalMeterBar> createState() => _PortalMeterBarState();
}

class _PortalMeterBarState extends State<PortalMeterBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: portalMeterDuration,
  );
  double _from = 0;
  double _to = 0;
  bool _ready = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) return;
    _ready = true;
    _to = (widget.value ?? 0).clamp(0.0, 1.0);
    if (!portalMotionActive(context) || widget.value == null) {
      _from = _to;
      _controller.value = 1;
      return;
    }
    _from = 0;
    _controller.forward(from: 0);
  }

  @override
  void didUpdateWidget(covariant PortalMeterBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = (widget.value ?? 0).clamp(0.0, 1.0);
    if (next == _to && widget.value == oldWidget.value) return;
    final shown = _shown;
    _from = shown;
    _to = next;
    if (!portalMotionActive(context) || widget.value == null) {
      _controller.value = 1;
      return;
    }
    _controller.forward(from: 0);
  }

  double get _shown {
    final t = portalFocusCurve.transform(_controller.value);
    return _from + (_to - _from) * t;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.value == null) {
      return LinearProgressIndicator(
        minHeight: widget.minHeight,
        backgroundColor: widget.backgroundColor,
        color: widget.color,
        valueColor: widget.valueColor,
      );
    }
    if (!portalIsWide(context) || reduceMotionOf(context)) {
      return LinearProgressIndicator(
        value: widget.value,
        minHeight: widget.minHeight,
        backgroundColor: widget.backgroundColor,
        color: widget.color,
        valueColor: widget.valueColor,
      );
    }
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return LinearProgressIndicator(
          value: _shown,
          minHeight: widget.minHeight,
          backgroundColor: widget.backgroundColor,
          color: widget.color,
          valueColor: widget.valueColor,
        );
      },
    );
  }
}

/// 0→1 driver for rings and charts. Phone layouts receive 1 immediately.
class PortalReveal extends StatefulWidget {
  const PortalReveal({super.key, required this.builder});

  final Widget Function(BuildContext context, double t) builder;

  @override
  State<PortalReveal> createState() => _PortalRevealState();
}

class _PortalRevealState extends State<PortalReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: portalMeterDuration,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (!portalMotionActive(context)) {
      _controller.value = 1;
      return;
    }
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!portalIsWide(context) || reduceMotionOf(context)) {
      return widget.builder(context, 1);
    }
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = portalFocusCurve.transform(_controller.value);
        return widget.builder(context, t);
      },
    );
  }
}
