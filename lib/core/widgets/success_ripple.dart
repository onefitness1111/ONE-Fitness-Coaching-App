import "dart:async";
import "dart:math" as math;
import "dart:ui" as ui;

import "package:flutter/foundation.dart";
import "package:flutter/material.dart";

import "../motion/motion.dart";
import "../motion/tactile_press.dart";
import "../theme/app_colors.dart";

/// The four confirmed-success moments that play Soft Ripple.
enum SuccessRippleEvent { purchase, booking, workout, nutrition }

/// One receipt row under the success title.
class SuccessRippleDetail {
  const SuccessRippleDetail(this.label, this.value);

  final String label;
  final String value;
}

/// Past-tense title for a confirmed event.
String successRippleTitle(SuccessRippleEvent event) {
  switch (event) {
    case SuccessRippleEvent.purchase:
      return "Purchase complete";
    case SuccessRippleEvent.booking:
      return "Session booked";
    case SuccessRippleEvent.workout:
      return "Workout logged";
    case SuccessRippleEvent.nutrition:
      return "Meal logged";
  }
}

/// Present-tense title shown while the ripple is still crossing the card.
String successRipplePendingTitle(SuccessRippleEvent event) {
  switch (event) {
    case SuccessRippleEvent.purchase:
      return "Confirm purchase";
    case SuccessRippleEvent.booking:
      return "Confirm booking";
    case SuccessRippleEvent.workout:
      return "Saving workout";
    case SuccessRippleEvent.nutrition:
      return "Saving meal";
  }
}

/// Purchase and booking hold for Done. Workout and meal logs leave on their own.
bool successRippleHolds(SuccessRippleEvent event) =>
    event == SuccessRippleEvent.purchase || event == SuccessRippleEvent.booking;

/// Soft Ripple overlay. One instance at a time. Safe if the caller unmounts.
///
/// Light theme keeps the approved dark card so the white bloom and ring still
/// read; a white ripple on a white page would disappear.
class SuccessRipple {
  SuccessRipple._();

  static const overlayKey = Key("success-ripple");
  static const doneKey = Key("success-ripple-done");
  static const checkKey = Key("success-ripple-check");
  static const cardKey = Key("success-ripple-card");

  static OverlayEntry? _entry;
  static Completer<void>? _done;
  static bool _presenting = false;

  /// True while a ripple is on screen. Tests and call sites use this to
  /// refuse a second presentation.
  static bool get isShowing => _presenting;

  /// Clears a leftover overlay. Tests call this between cases.
  @visibleForTesting
  static void resetForTest() {
    _entry?.remove();
    _entry = null;
    if (_done != null && !_done!.isCompleted) _done!.complete();
    _done = null;
    _presenting = false;
  }

  /// Shows the ripple only when [confirmed] is true. Failures and retries
  /// pass false and nothing appears.
  static Future<void> afterServer(
    BuildContext context, {
    required bool confirmed,
    required SuccessRippleEvent event,
    String? subtitle,
    List<SuccessRippleDetail> details = const [],
  }) {
    if (!confirmed) return Future<void>.value();
    return present(
      context,
      event: event,
      subtitle: subtitle,
      details: details,
    );
  }

  /// Purchase or booking: held card with Done. Workout or meal: brief card.
  static Future<void> present(
    BuildContext context, {
    required SuccessRippleEvent event,
    String? subtitle,
    List<SuccessRippleDetail> details = const [],
  }) {
    if (_presenting) return Future<void>.value();
    if (!context.mounted) return Future<void>.value();
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return Future<void>.value();

    _presenting = true;
    final finished = Completer<void>();
    _done = finished;
    final held = successRippleHolds(event);

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (overlayContext) {
        return SuccessRippleOverlay(
          event: event,
          held: held,
          subtitle: subtitle,
          details: details,
          onDismiss: () => _dismiss(entry, finished),
        );
      },
    );
    _entry = entry;
    overlay.insert(entry);
    return finished.future;
  }

  static void _dismiss(OverlayEntry entry, Completer<void> finished) {
    if (_entry == entry) {
      entry.remove();
      _entry = null;
      _presenting = false;
    }
    if (!finished.isCompleted) finished.complete();
    if (identical(_done, finished)) _done = null;
  }
}

/// The painted success card. Tests pump this directly.
class SuccessRippleOverlay extends StatefulWidget {
  const SuccessRippleOverlay({
    super.key,
    required this.event,
    required this.held,
    required this.onDismiss,
    this.subtitle,
    this.details = const [],
  });

  final SuccessRippleEvent event;
  final bool held;
  final VoidCallback onDismiss;
  final String? subtitle;
  final List<SuccessRippleDetail> details;

  @override
  State<SuccessRippleOverlay> createState() => _SuccessRippleOverlayState();
}

class _SuccessRippleOverlayState extends State<SuccessRippleOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c;
  ui.FragmentProgram? _program;
  bool _closing = false;
  bool _hapticFired = false;

  Duration get _duration =>
      widget.held ? const Duration(milliseconds: 1760) : motionRippleBrief;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(vsync: this, duration: _duration);
    _loadShader();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _fireHaptic();
      if (reduceMotionOf(context)) {
        _c.duration = motionRippleFade;
      }
      _c.forward().whenComplete(_onFinished);
    });
  }

  Future<void> _loadShader() async {
    if (kIsWeb) return;
    try {
      final program = await ui.FragmentProgram.fromAsset(
        "shaders/soft_ripple.frag",
      );
      if (mounted) setState(() => _program = program);
    } catch (_) {
      // Web, tests, and devices without the shader keep the blur fallback.
    }
  }

  void _fireHaptic() {
    if (_hapticFired) return;
    _hapticFired = true;
    if (kIsWeb) return;
    motionHapticSuccess(context);
  }

  void _onFinished() {
    if (!mounted || widget.held || _closing) return;
    _close();
  }

  void _close() {
    if (_closing) return;
    _closing = true;
    widget.onDismiss();
  }

  void _skipBrief() {
    if (widget.held) return;
    _c.stop();
    _close();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = reduceMotionOf(context);
    return Material(
      type: MaterialType.transparency,
      child: GestureDetector(
        key: SuccessRipple.overlayKey,
        behavior: HitTestBehavior.opaque,
        onTap: widget.held ? null : _skipBrief,
        child: ColoredBox(
          color: AppColors.palette.isDark
              ? const Color(0x99000000)
              : const Color(0x66111113),
          child: SafeArea(
            child: Center(
              child: AnimatedBuilder(
                animation: _c,
                builder: (context, _) {
                  final t = reduced
                      ? Curves.easeOut.transform(_c.value)
                      : _c.value;
                  return Opacity(
                    opacity: reduced
                        ? t.clamp(0.0, 1.0)
                        : (widget.held
                              ? 1.0
                              : (t < 0.82
                                    ? 1.0
                                    : (1.0 - ((t - 0.82) / 0.18)).clamp(
                                        0.0,
                                        1.0,
                                      ))),
                    child: _SuccessCard(
                      event: widget.event,
                      held: widget.held,
                      subtitle: widget.subtitle,
                      details: widget.details,
                      progress: t,
                      reduced: reduced,
                      program: _program,
                      onDone: _close,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SuccessCard extends StatelessWidget {
  const _SuccessCard({
    required this.event,
    required this.held,
    required this.progress,
    required this.reduced,
    required this.onDone,
    this.subtitle,
    this.details = const [],
    this.program,
  });

  final SuccessRippleEvent event;
  final bool held;
  final double progress;
  final bool reduced;
  final VoidCallback onDone;
  final String? subtitle;
  final List<SuccessRippleDetail> details;
  final ui.FragmentProgram? program;

  static const _card = Color(0xFF161617);
  static const _line = Color(0xFF2A2A2C);
  static const _mute = Color(0xFF8B8A85);

  @override
  Widget build(BuildContext context) {
    final wave = reduced
        ? 0.0
        : motionLuxuryCurve.transform((progress / 0.28).clamp(0.0, 1.0));
    final titleT = reduced
        ? 1.0
        : motionLuxuryCurve.transform(
            ((progress - 0.22) / 0.18).clamp(0.0, 1.0),
          );
    final ringT = reduced
        ? 1.0
        : motionLuxuryCurve.transform(
            ((progress - (held ? 0.42 : 0.28)) / 0.22).clamp(0.0, 1.0),
          );
    final checkT = reduced
        ? 1.0
        : motionLuxuryCurve.transform(
            ((progress - (held ? 0.62 : 0.48)) / 0.22).clamp(0.0, 1.0),
          );
    final title = titleT > 0.5
        ? successRippleTitle(event)
        : successRipplePendingTitle(event);
    final gold = AppColors.statusYellow;

    final body = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: DecoratedBox(
        key: SuccessRipple.cardKey,
        decoration: BoxDecoration(
          color: _card,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: _line),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 72,
                height: 72,
                child: CustomPaint(
                  key: SuccessRipple.checkKey,
                  painter: _CheckRingPainter(
                    ring: ringT,
                    check: checkT,
                    gold: gold,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
                ),
              ),
              if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  subtitle!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: _mute, fontSize: 14),
                ),
              ],
              if (details.isNotEmpty) ...[
                const SizedBox(height: 14),
                const Divider(color: _line, height: 1),
                const SizedBox(height: 10),
                for (final row in details)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            row.label,
                            style: const TextStyle(color: _mute, fontSize: 13),
                          ),
                        ),
                        Text(
                          row.value,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
              if (held) ...[
                const SizedBox(height: 18),
                TactilePress.button(
                  child: SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      key: SuccessRipple.doneKey,
                      onPressed: onDone,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: const StadiumBorder(),
                        textStyle: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                          fontFamily: Theme.of(
                            context,
                          ).textTheme.bodyMedium?.fontFamily,
                        ),
                      ),
                      child: const Text("Done"),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 22),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: Stack(
          children: [
            body,
            if (!reduced && wave > 0 && wave < 1)
              Positioned.fill(
                child: IgnorePointer(
                  child: _RippleGlass(
                    progress: wave,
                    program: program,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Glass wave. Shader refraction on capable devices; blur and bloom elsewhere.
class _RippleGlass extends StatelessWidget {
  const _RippleGlass({required this.progress, this.program});

  final double progress;
  final ui.FragmentProgram? program;

  @override
  Widget build(BuildContext context) {
    // Widget tests and the web renderer cannot host the refraction shader.
    // Blur plus bloom keeps the glass read without blocking a frame capture.
    final inWidgetTest = WidgetsBinding.instance.runtimeType
        .toString()
        .contains("TestWidgetsFlutterBinding");
    final bloomOnly = CustomPaint(
      painter: _RippleBloomPainter(progress: progress),
      child: const SizedBox.expand(),
    );
    final fallback = inWidgetTest
        ? bloomOnly
        : CustomPaint(
            painter: _RippleBloomPainter(progress: progress),
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(
                sigmaX: 7 * (1.0 - progress * 0.4),
                sigmaY: 7 * (1.0 - progress * 0.4),
              ),
              child: const SizedBox.expand(),
            ),
          );
    if (kIsWeb ||
        inWidgetTest ||
        program == null ||
        !ui.ImageFilter.isShaderFilterSupported) {
      return fallback;
    }
    try {
      // Engine writes uSize (floats 0–1) and the input sampler.
      final shader = program!.fragmentShader()
        ..setFloat(2, progress)
        ..setFloat(3, 1);
      return BackdropFilter(
        filter: ui.ImageFilter.shader(shader),
        child: CustomPaint(
          painter: _RippleBloomPainter(progress: progress),
          child: const SizedBox.expand(),
        ),
      );
    } catch (_) {
      return fallback;
    }
  }
}

class _RippleBloomPainter extends CustomPainter {
  const _RippleBloomPainter({required this.progress});

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final origin = Offset(size.width / 2, size.height * 0.86);
    final radius = ui.lerpDouble(28, size.longestSide * 1.05, progress)!;
    final fade = (1.0 - progress * 0.55).clamp(0.0, 1.0);
    final bloom = Paint()
      ..shader = ui.Gradient.radial(
        origin,
        radius,
        [
          Colors.white.withValues(alpha: 0.78 * fade),
          Colors.white.withValues(alpha: 0.34 * fade),
          Colors.white.withValues(alpha: 0),
        ],
        const [0.0, 0.42, 1.0],
      );
    canvas.drawCircle(origin, radius, bloom);
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = Colors.white.withValues(alpha: 0.85 * fade);
    canvas.drawCircle(origin, radius, ring);
  }

  @override
  bool shouldRepaint(_RippleBloomPainter oldDelegate) =>
      oldDelegate.progress != progress;
}

class _CheckRingPainter extends CustomPainter {
  const _CheckRingPainter({
    required this.ring,
    required this.check,
    required this.gold,
  });

  final double ring;
  final double check;
  final Color gold;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2 - 4;
    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..color = Colors.white;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      2 * math.pi * ring,
      false,
      ringPaint,
    );
    if (ring > 0.92) {
      final hairline = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = gold.withValues(alpha: 0.55);
      canvas.drawCircle(center, radius + 3.5, hairline);
    }
    if (check <= 0) return;
    final path = Path()
      ..moveTo(center.dx - radius * 0.38, center.dy + radius * 0.02)
      ..lineTo(center.dx - radius * 0.08, center.dy + radius * 0.32)
      ..lineTo(center.dx + radius * 0.42, center.dy - radius * 0.28);
    final metric = path.computeMetrics().first;
    final drawn = metric.extractPath(0, metric.length * check);
    final checkPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = Colors.white;
    canvas.drawPath(drawn, checkPaint);
  }

  @override
  bool shouldRepaint(_CheckRingPainter oldDelegate) =>
      oldDelegate.ring != ring ||
      oldDelegate.check != check ||
      oldDelegate.gold != gold;
}
