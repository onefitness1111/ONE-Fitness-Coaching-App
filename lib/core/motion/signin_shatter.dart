import "dart:async";
import "dart:ui" as ui;

import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_riverpod/flutter_riverpod.dart";
import "package:lucide_flutter/lucide_flutter.dart";

import "../../data/providers/client_providers.dart";
import "../../data/providers/trainer_providers.dart";
import "../theme/app_colors.dart";
import "../widgets/app_card.dart";
import "../widgets/elastic_switch.dart";
import "motion.dart";
import "signin_shatter_logic.dart";

const _surface = Color(0xFF000000);
const _surfaceEdge = Color(0xFF08080A);
const _crack = Color(0xFFFFFFFF);
const _silver = Color(0xFFD8D8DE);
const _glass = Color(0xFF121216);

void _haptic(Future<void> Function() haptic) {
  try {
    haptic();
  } catch (_) {}
}

/// Paints the matte-black surface, white spiderweb, and falling shards.
class SignInShatterPainter extends CustomPainter {
  SignInShatterPainter({
    required this.network,
    required this.stage,
    required this.crackT,
    required this.shatterT,
    required this.promptOpacity,
  });

  final SignInShatterNetwork network;
  final int stage;
  final double crackT;
  final double shatterT;
  final double promptOpacity;

  @override
  void paint(Canvas canvas, Size size) {
    if (shatterT <= 0) {
      canvas.drawRect(Offset.zero & size, Paint()..color = _surface);
      canvas.drawRect(
        Offset.zero & size,
        Paint()
          ..shader = ui.Gradient.radial(
            network.origin,
            size.shortestSide * 0.72,
            const [_surface, _surfaceEdge],
          ),
      );
    }

    if (stage > 0 && shatterT <= 0) {
      if (stage >= 2) {
        _paintFacets(canvas, size, appear: crackT.clamp(0.0, 1.0));
      }
      _paintCracks(canvas, size);
      _paintImpactCore(canvas, appear: crackT.clamp(0.0, 1.0));
    }

    if (shatterT > 0) {
      _paintShards(canvas, size);
    }
  }

  void _paintGlassSheen(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(size.width * 0.08, 0),
          Offset(size.width * 0.72, size.height * 0.55),
          [
            _silver.withValues(alpha: 0.10),
            _silver.withValues(alpha: 0.0),
            _crack.withValues(alpha: 0.04),
          ],
          const [0.0, 0.42, 1.0],
        ),
    );
  }

  void _paintFacets(Canvas canvas, Size size, {required double appear}) {
    _paintGlassSheen(canvas, size);
    for (final shard in network.shards) {
      if (shard.vertices.length < 3) continue;
      final path = Path()..addPolygon(shard.vertices, true);
      final fill = Color.lerp(
        const Color(0xFF050507),
        const Color(0xFF3C3C44),
        0.22 + shard.sheen * 0.62,
      )!;
      canvas.drawPath(path, Paint()..color = fill.withValues(alpha: appear));
      final bounds = path.getBounds();
      if (bounds.isEmpty) continue;
      canvas.drawPath(
        path,
        Paint()
          ..shader = ui.Gradient.linear(
            bounds.topLeft,
            bounds.bottomRight,
            [
              _crack.withValues(alpha: 0.04 * appear),
              _silver.withValues(alpha: 0.42 * shard.sheen * appear),
              _crack.withValues(alpha: 0.0),
            ],
            const [0.0, 0.36, 1.0],
          ),
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = _surface.withValues(alpha: 0.55 * appear)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6,
      );
    }
  }

  void _paintCracks(Canvas canvas, Size size) {
    final appear = crackT.clamp(0.0, 1.0);
    if (appear <= 0) return;
    final maxDist = network.size.longestSide;
    if (stage == 1) _paintGlassSheen(canvas, size);

    for (final segment in network.segmentsForStage(stage)) {
      if (segment.points.length < 2) continue;
      final drawn = Path()..moveTo(segment.points.first.dx, segment.points.first.dy);
      for (var i = 1; i < segment.points.length; i++) {
        drawn.lineTo(segment.points[i].dx, segment.points[i].dy);
      }

      final taper = (1.0 - (segment.distance / maxDist).clamp(0.0, 1.0));
      final core = (0.55 + 1.55 * taper) * segment.weight;
      final fade = appear;
      final heavy = stage >= 2;

      canvas.drawPath(
        drawn,
        Paint()
          ..color = _silver.withValues(alpha: (heavy ? 0.22 : 0.14) * fade)
          ..style = PaintingStyle.stroke
          ..strokeWidth = core + (heavy ? 5.4 : 3.6)
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.4),
      );
      canvas.drawPath(
        drawn,
        Paint()
          ..color = _crack.withValues(alpha: (heavy ? 0.55 : 0.38) * fade)
          ..style = PaintingStyle.stroke
          ..strokeWidth = core + (heavy ? 1.8 : 1.1)
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
      canvas.drawPath(
        drawn,
        Paint()
          ..color = _crack.withValues(alpha: fade)
          ..style = PaintingStyle.stroke
          ..strokeWidth = core
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }
  }

  void _paintImpactCore(Canvas canvas, {required double appear}) {
    if (appear <= 0) return;
    final radius = stage >= 2 ? 34.0 : 22.0;
    canvas.drawCircle(
      network.origin,
      radius,
      Paint()
        ..color = _crack.withValues(alpha: 0.28 * appear)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14),
    );
    canvas.drawCircle(
      network.origin,
      stage >= 2 ? 8 : 5.5,
      Paint()..color = _crack.withValues(alpha: 0.92 * appear),
    );
    canvas.drawCircle(
      network.origin,
      stage >= 2 ? 4.5 : 3.2,
      Paint()..color = _silver.withValues(alpha: appear),
    );
  }

  void _paintShards(Canvas canvas, Size size) {
    void paintShard(SignInShatterShard shard, {required bool micro}) {
      final local = ((shatterT - shard.delay) / (1.0 - shard.delay)).clamp(0.0, 1.0);
      final eased = motionLuxuryCurve.transform(local);
      final dir = shard.centroid - network.origin;
      final mag = dir.distance == 0 ? 1.0 : dir.distance;
      final unit = dir / mag;
      final fly = unit * ((micro ? 40 : 70) + (micro ? 180 : 260) * eased) +
          Offset(0, (micro ? 120 : 180) * eased * eased);
      final path = Path()..addPolygon(shard.vertices, true);

      canvas.save();
      canvas.translate(shard.centroid.dx + fly.dx, shard.centroid.dy + fly.dy);
      canvas.rotate(shard.spin * eased);
      canvas.scale(1.0 + 0.04 * eased);
      canvas.translate(-shard.centroid.dx, -shard.centroid.dy);

      final opacity = (1.0 - eased * 0.18).clamp(0.0, 1.0);
      final fill = Color.lerp(_surface, _glass, 0.4 + shard.sheen * 0.4)!;
      canvas.drawPath(path, Paint()..color = fill.withValues(alpha: opacity));
      final bounds = path.getBounds();
      if (!bounds.isEmpty) {
        canvas.drawPath(
          path,
          Paint()
            ..shader = ui.Gradient.linear(
              bounds.topLeft,
              bounds.bottomRight,
              [
                _crack.withValues(alpha: 0.0),
                _silver.withValues(alpha: 0.34 * shard.sheen * opacity),
                _crack.withValues(alpha: 0.0),
              ],
              const [0.0, 0.4, 1.0],
            ),
        );
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = _crack.withValues(alpha: 0.92 * opacity)
          ..style = PaintingStyle.stroke
          ..strokeWidth = micro ? 0.8 : 1.25
          ..strokeJoin = StrokeJoin.miter,
      );
      canvas.restore();
    }

    for (final shard in network.shards) {
      paintShard(shard, micro: false);
    }
    for (final shard in network.microShards) {
      paintShard(shard, micro: true);
    }
  }

  @override
  bool shouldRepaint(covariant SignInShatterPainter oldDelegate) {
    return oldDelegate.stage != stage ||
        oldDelegate.crackT != crackT ||
        oldDelegate.shatterT != shatterT ||
        oldDelegate.network != network ||
        oldDelegate.promptOpacity != promptOpacity;
  }
}

/// Full-screen overlay. Dashboard stays mounted underneath.
class SignInShatterOverlay extends StatefulWidget {
  const SignInShatterOverlay({
    super.key,
    required this.mode,
    required this.onDone,
    this.reduceMotion = false,
  });

  final SignInShatterMode mode;
  final VoidCallback onDone;
  final bool reduceMotion;

  @override
  State<SignInShatterOverlay> createState() => SignInShatterOverlayState();
}

class SignInShatterOverlayState extends State<SignInShatterOverlay>
    with TickerProviderStateMixin {
  late final SignInShatterMachine machine;
  late final AnimationController crack;
  late final AnimationController shatter;
  late final AnimationController shake;
  late final AnimationController fade;
  SignInShatterNetwork? network;
  Size? lastSize;
  Timer? _auto2;
  Timer? _shatterHold;
  double shakeAmp = 0;
  bool _done = false;

  @visibleForTesting
  SignInShatterMachine get debugMachine => machine;

  @override
  void initState() {
    super.initState();
    machine = SignInShatterMachine(
      mode: widget.mode,
      reduceMotion: widget.reduceMotion,
    );
    crack = AnimationController(vsync: this, duration: motionShatterCrack);
    shatter = AnimationController(vsync: this, duration: motionShatterBreak);
    shake = AnimationController(vsync: this, duration: motionShatterShake);
    fade = AnimationController(vsync: this, duration: motionShatterFade);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.reduceMotion) {
        fade.forward().whenComplete(_finish);
        return;
      }
      if (widget.mode == SignInShatterMode.auto) {
        _fireStage(Offset(
          (lastSize?.width ?? 390) * 0.52,
          (lastSize?.height ?? 844) * 0.46,
        ));
        _auto2 = Timer(motionShatterStageGap, () {
          if (mounted) _fireStage(machine.origin);
        });
      }
    });
  }

  @override
  void dispose() {
    _auto2?.cancel();
    _shatterHold?.cancel();
    crack.dispose();
    shatter.dispose();
    shake.dispose();
    fade.dispose();
    super.dispose();
  }

  void _finish() {
    if (_done) return;
    _done = true;
    machine.complete();
    widget.onDone();
  }

  void _ensureNetwork(Size size, Offset origin) {
    if (network != null &&
        lastSize == size &&
        (network!.origin - origin).distance < 0.5) {
      return;
    }
    lastSize = size;
    network = generateSignInShatterNetwork(origin: origin, size: size);
  }

  void _fireStage(Offset origin) {
    final next = machine.advance(tapOrigin: machine.stage == 0 ? origin : null);
    if (next == null) return;
    final size = lastSize ?? MediaQuery.sizeOf(context);
    _ensureNetwork(size, machine.origin == Offset.zero ? origin : machine.origin);
    crack
      ..duration = motionDurationOf(context, motionShatterCrack)
      ..forward(from: 0);
    if (next == 1) {
      shakeAmp = 3.4;
      shake.forward(from: 0);
      _haptic(HapticFeedback.mediumImpact);
    } else if (next == 2) {
      shakeAmp = 6.4;
      shake.forward(from: 0);
      _haptic(HapticFeedback.heavyImpact);
      _shatterHold = Timer(motionShatterCrack, _beginShatter);
    }
    setState(() {});
  }

  void _beginShatter() {
    if (!mounted) return;
    machine.beginShatter();
    shatter.forward(from: 0).whenComplete(_finish);
    setState(() {});
  }

  void _onTap(TapDownDetails details) {
    if (!machine.acceptsTap) return;
    _fireStage(details.localPosition);
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.expand(
      child: LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        lastSize = size;
        if (machine.origin == Offset.zero) {
          machine.origin = Offset(size.width * 0.52, size.height * 0.46);
        }
        network ??= generateSignInShatterNetwork(
          origin: machine.origin,
          size: size,
        );

        if (widget.reduceMotion) {
          return FadeTransition(
            opacity: Tween<double>(begin: 1, end: 0).animate(
              CurvedAnimation(parent: fade, curve: motionLuxuryCurve),
            ),
            child: const ColoredBox(
              key: Key("signin-shatter-overlay"),
              color: _surface,
            ),
          );
        }

        return GestureDetector(
          key: const Key("signin-shatter-overlay"),
          behavior: HitTestBehavior.opaque,
          onTapDown: _onTap,
          child: AnimatedBuilder(
            animation: Listenable.merge([crack, shatter, shake, fade]),
            builder: (context, _) {
              final shakeOffset = signInShatterShakeOffset(shake.value, shakeAmp);
              return Transform.translate(
                offset: shakeOffset,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    CustomPaint(
                      painter: SignInShatterPainter(
                        network: network!,
                        stage: machine.stage,
                        crackT: machine.stage == 0 ? 0 : crack.value,
                        shatterT: machine.phase == SignInShatterPhase.shattering ||
                                machine.phase == SignInShatterPhase.done
                            ? shatter.value
                            : 0,
                        promptOpacity: machine.showPrompt ? 1 : 0,
                      ),
                    ),
                    if (widget.mode == SignInShatterMode.tap &&
                        machine.stage == 0)
                      const IgnorePointer(child: _TapPrompt(filled: 0)),
                  ],
                ),
              );
            },
          ),
        );
      },
    ),
    );
  }
}

class _TapPrompt extends StatelessWidget {
  const _TapPrompt({required this.filled});

  final int filled;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        key: const Key("signin-shatter-prompt"),
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            "Tap twice to enter",
            style: TextStyle(
              color: _crack,
              fontSize: 16,
              fontWeight: FontWeight.w500,
              letterSpacing: 0.4,
              fontFamily: "Roboto",
            ),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < 2; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: i < filled ? _crack : _crack.withValues(alpha: 0.28),
                    border: Border.all(color: _crack.withValues(alpha: 0.7)),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// Drops the shatter overlay over the signed-in shell after a fresh sign-in.
class SignInShatterHost extends ConsumerStatefulWidget {
  const SignInShatterHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<SignInShatterHost> createState() => _SignInShatterHostState();
}

class _SignInShatterHostState extends ConsumerState<SignInShatterHost> {
  SignInShatterMode? _active;
  bool _prefsReady = false;
  bool _enabled = true;
  bool _reduceMotion = false;

  @override
  void initState() {
    super.initState();
    SignInShatterGate.instance.addListener(_onGate);
    _loadPrefs();
  }

  @override
  void dispose() {
    SignInShatterGate.instance.removeListener(_onGate);
    super.dispose();
  }

  Future<void> _loadPrefs() async {
    final enabled = await SignInShatterPrefs().isEnabled();
    if (!mounted) return;
    setState(() {
      _enabled = enabled;
      _prefsReady = true;
    });
    _maybeStart();
  }

  void _onGate() {
    if (mounted) setState(() {});
    _maybeStart();
  }

  bool get _signedIn {
    final client = ref.read(clientSignedInProvider);
    final staff = ref.read(trainerAuthProvider);
    return client || staff != null;
  }

  void _maybeStart() {
    if (!_signedIn) {
      if (SignInShatterGate.instance.isArmed) {
        SignInShatterGate.instance.disarm();
      }
      if (_active != null && mounted) setState(() => _active = null);
      return;
    }
    if (_active != null) return;
    final pending = SignInShatterGate.instance.pending;
    if (pending == null) return;
    if (!_prefsReady) return;
    if (!_enabled) {
      SignInShatterGate.instance.consume();
      return;
    }
    SignInShatterGate.instance.consume();
    setState(() {
      _active = pending;
      _reduceMotion = reduceMotionOf(context);
    });
  }

  @override
  Widget build(BuildContext context) {
    final client = ref.watch(clientSignedInProvider);
    final staff = ref.watch(trainerAuthProvider);
    final signedIn = client || staff != null;
    if (!signedIn && SignInShatterGate.instance.isArmed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeStart();
      });
    } else if (signedIn &&
        SignInShatterGate.instance.isArmed &&
        _active == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeStart();
      });
    }

    final overlay = _active != null && signedIn;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (overlay)
          SignInShatterOverlay(
            mode: _active!,
            reduceMotion: _reduceMotion || reduceMotionOf(context),
            onDone: () {
              if (mounted) setState(() => _active = null);
            },
          ),
        if (signedIn &&
            SignInShatterGate.instance.isArmed &&
            _active == null &&
            _enabled)
          const ColoredBox(color: _surface),
      ],
    );
  }
}

/// Settings row. ON by default, stored on this device.
class SignInShatterSetting extends StatefulWidget {
  const SignInShatterSetting({super.key});

  @override
  State<SignInShatterSetting> createState() => _SignInShatterSettingState();
}

class _SignInShatterSettingState extends State<SignInShatterSetting> {
  bool _enabled = true;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final enabled = await SignInShatterPrefs().isEnabled();
    if (!mounted) return;
    setState(() {
      _enabled = enabled;
      _loaded = true;
    });
  }

  Future<void> _toggle(bool value) async {
    setState(() => _enabled = value);
    await SignInShatterPrefs().setEnabled(value);
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const SizedBox.shrink();
    return AppCard(
      key: const Key("signin-shatter-setting"),
      child: Row(
        children: [
          Icon(LucideIcons.sparkles, size: 18, color: AppColors.gold),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  "Sign-in shatter animation",
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    _enabled
                        ? "On. The black screen cracks open after you sign in."
                        : "Off. Sign-in goes straight to the Dashboard.",
                    style: TextStyle(fontSize: 12, color: AppColors.mute),
                  ),
                ),
              ],
            ),
          ),
          ElasticSwitch(
            value: _enabled,
            onChanged: _toggle,
            activeThumbColor: AppColors.gold,
          ),
        ],
      ),
    );
  }
}

/// Sample Dashboard used by the demo capture and widget tests.
class SignInShatterSampleDashboard extends StatelessWidget {
  const SignInShatterSampleDashboard({super.key, this.light = false});

  final bool light;

  @override
  Widget build(BuildContext context) {
    final bg = light ? const Color(0xFFF4F4F5) : const Color(0xFF000000);
    final card = light ? Colors.white : const Color(0xFF161617);
    final txt = light ? const Color(0xFF111113) : Colors.white;
    final mute = light ? const Color(0xFF6B6B70) : const Color(0xFF8B8A85);
    return ColoredBox(
      color: bg,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                "ONE FITNESS",
                style: TextStyle(
                  color: mute,
                  fontSize: 11,
                  letterSpacing: 1.6,
                  fontWeight: FontWeight.w700,
                  fontFamily: "Roboto",
                ),
              ),
              const SizedBox(height: 6),
              Text(
                "Dashboard",
                style: TextStyle(
                  color: txt,
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  fontFamily: "Roboto",
                ),
              ),
              const SizedBox(height: 18),
              _SampleCard(card: card, txt: txt, mute: mute, title: "Today", body: "Upper strength  ·  6:30 AM"),
              const SizedBox(height: 10),
              _SampleCard(card: card, txt: txt, mute: mute, title: "This week", body: "3 of 4 sessions booked"),
              const SizedBox(height: 10),
              _SampleCard(card: card, txt: txt, mute: mute, title: "Coach note", body: "Keep the last set crisp. Rest fully."),
            ],
          ),
        ),
      ),
    );
  }
}

class _SampleCard extends StatelessWidget {
  const _SampleCard({
    required this.card,
    required this.txt,
    required this.mute,
    required this.title,
    required this.body,
  });

  final Color card;
  final Color txt;
  final Color mute;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: card,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: TextStyle(color: mute, fontSize: 12, fontWeight: FontWeight.w600, fontFamily: "Roboto")),
          const SizedBox(height: 6),
          Text(body, style: TextStyle(color: txt, fontSize: 16, fontWeight: FontWeight.w600, fontFamily: "Roboto")),
        ],
      ),
    );
  }
}

/// Plays Face ID auto-crack, then the interactive 2-tap shatter.
class SignInShatterDemo extends StatefulWidget {
  const SignInShatterDemo({super.key});

  @override
  State<SignInShatterDemo> createState() => SignInShatterDemoState();
}

class SignInShatterDemoState extends State<SignInShatterDemo> {
  int _pass = 0;
  bool _overlay = true;

  @visibleForTesting
  int get pass => _pass;

  void replayTapPass() {
    setState(() {
      _pass = 1;
      _overlay = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final mode = _pass == 0 ? SignInShatterMode.auto : SignInShatterMode.tap;
    return Material(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const SignInShatterSampleDashboard(),
          if (_overlay)
            SignInShatterOverlay(
              key: ValueKey("demo-overlay-$_pass"),
              mode: mode,
              onDone: () {
                if (!mounted) return;
                setState(() => _overlay = false);
              },
            ),
          Positioned(
            left: 16,
            right: 16,
            bottom: 28,
            child: IgnorePointer(
              child: Text(
                _pass == 0 ? "Face ID  ·  hands-free auto-crack" : "Standard sign-in  ·  tap twice",
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: _overlay ? 0.0 : 0.72),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.3,
                  fontFamily: "Roboto",
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
