import "dart:math" as math;
import "dart:ui";

import "package:flutter/foundation.dart";
import "package:shared_preferences/shared_preferences.dart";

/// How the shatter overlay is driven after a completed sign-in.
enum SignInShatterMode {
  /// Face ID / biometric: three cracks fire on their own.
  auto,

  /// Email, password, Apple, Google, or signup: three taps.
  tap,
}

/// Overlay lifetime. [waiting] is the intact matte-black tap prompt.
enum SignInShatterPhase { waiting, cracking, shattering, fading, done }

/// SharedPreferences key. Missing means ON.
const kSignInShatterPrefKey = "signin_shatter_enabled";

/// Local on/off for the sign-in shatter. Defaults to ON.
class SignInShatterPrefs {
  SignInShatterPrefs({Future<SharedPreferences> Function()? preferences})
      : _preferences = preferences ?? SharedPreferences.getInstance;

  final Future<SharedPreferences> Function() _preferences;

  Future<bool> isEnabled() async {
    try {
      final prefs = await _preferences();
      return prefs.getBool(kSignInShatterPrefKey) ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<void> setEnabled(bool value) async {
    final prefs = await _preferences();
    await prefs.setBool(kSignInShatterPrefKey, value);
  }
}

/// Arms the overlay for the next Dashboard mount after a fresh sign-in.
///
/// Session restore, warm resume, password reset, and MFA prompts never
/// arm this. The host consumes the pending mode once the Dashboard is
/// actually on screen.
class SignInShatterGate extends ChangeNotifier {
  SignInShatterGate();

  static final SignInShatterGate instance = SignInShatterGate();

  SignInShatterMode? _pending;

  SignInShatterMode? get pending => _pending;

  bool get isArmed => _pending != null;

  void arm(SignInShatterMode mode) {
    _pending = mode;
    notifyListeners();
  }

  void disarm() {
    if (_pending == null) return;
    _pending = null;
    notifyListeners();
  }

  /// Returns and clears the pending mode.
  SignInShatterMode? consume() {
    final mode = _pending;
    _pending = null;
    if (mode != null) notifyListeners();
    return mode;
  }

  @visibleForTesting
  void reset() {
    _pending = null;
    notifyListeners();
  }
}

/// Arms [mode], runs [action], and disarms if [action] throws.
Future<T> armSignInShatter<T>(
  SignInShatterMode mode,
  Future<T> Function() action,
) async {
  SignInShatterGate.instance.arm(mode);
  try {
    return await action();
  } catch (e) {
    SignInShatterGate.instance.disarm();
    rethrow;
  }
}

/// Pure 3-stage state machine. The overlay widget owns timing and paint.
class SignInShatterMachine {
  SignInShatterMachine({
    required this.mode,
    required this.reduceMotion,
  }) : phase = reduceMotion
            ? SignInShatterPhase.fading
            : (mode == SignInShatterMode.auto
                ? SignInShatterPhase.cracking
                : SignInShatterPhase.waiting);

  final SignInShatterMode mode;
  final bool reduceMotion;

  SignInShatterPhase phase;
  int stage = 0;
  Offset origin = Offset.zero;

  bool get isFinished => phase == SignInShatterPhase.done;

  bool get acceptsTap =>
      !reduceMotion &&
      mode == SignInShatterMode.tap &&
      (phase == SignInShatterPhase.waiting ||
          phase == SignInShatterPhase.cracking) &&
      stage < 3;

  bool get showPrompt =>
      !reduceMotion &&
      mode == SignInShatterMode.tap &&
      phase == SignInShatterPhase.waiting;

  /// Advance one fracture stage. Returns the new stage, or null if ignored.
  int? advance({Offset? tapOrigin}) {
    if (reduceMotion) return null;
    if (phase == SignInShatterPhase.shattering ||
        phase == SignInShatterPhase.fading ||
        phase == SignInShatterPhase.done) {
      return null;
    }
    if (mode == SignInShatterMode.tap && stage >= 3) return null;
    if (mode == SignInShatterMode.auto && stage >= 3) return null;
    if (tapOrigin != null) origin = tapOrigin;
    stage += 1;
    phase = SignInShatterPhase.cracking;
    return stage;
  }

  void beginShatter() {
    if (reduceMotion) return;
    if (stage < 3) return;
    phase = SignInShatterPhase.shattering;
  }

  void complete() {
    phase = SignInShatterPhase.done;
  }
}

/// One jagged crack polyline, tagged with the stage that first draws it.
class SignInShatterSegment {
  const SignInShatterSegment({
    required this.points,
    required this.stage,
    required this.distance,
  });

  final List<Offset> points;
  final int stage;

  /// Mean distance from the impact origin, used to taper stroke width.
  final double distance;
}

/// A black polygon shard with a white fractured rim.
class SignInShatterShard {
  const SignInShatterShard({
    required this.vertices,
    required this.centroid,
    required this.spin,
    required this.delay,
  });

  final List<Offset> vertices;
  final Offset centroid;
  final double spin;

  /// 0–0.28 of the shatter timeline. Outer shards leave first.
  final double delay;
}

/// Precomputed spiderweb and shard mesh for one impact origin and size.
class SignInShatterNetwork {
  const SignInShatterNetwork({
    required this.origin,
    required this.size,
    required this.segments,
    required this.shards,
  });

  final Offset origin;
  final Size size;
  final List<SignInShatterSegment> segments;
  final List<SignInShatterShard> shards;

  Iterable<SignInShatterSegment> segmentsForStage(int stage) =>
      segments.where((s) => s.stage <= stage);
}

/// Builds a deterministic spiderweb from [origin] across [size].
SignInShatterNetwork generateSignInShatterNetwork({
  required Offset origin,
  required Size size,
  int seed = 7,
}) {
  final safeSize = Size(
    size.width <= 0 ? 1 : size.width,
    size.height <= 0 ? 1 : size.height,
  );
  final impact = Offset(
    origin.dx.clamp(8.0, safeSize.width - 8.0),
    origin.dy.clamp(8.0, safeSize.height - 8.0),
  );
  final rng = math.Random(seed ^ impact.dx.round() * 73856093 ^ impact.dy.round() * 19349663);
  final maxReach = _maxReach(impact, safeSize);
  const spokeCount = 13;
  final angles = <double>[];
  for (var i = 0; i < spokeCount; i++) {
    final base = (i / spokeCount) * math.pi * 2;
    angles.add(base + (rng.nextDouble() - 0.5) * 0.28);
  }

  // Fractions of each ray's own length to the screen edge, so stage 3
  // actually reaches all four sides instead of stopping on a circle.
  const ringFactors = <double>[0.12, 0.22, 0.36, 0.52, 0.70, 0.86, 1.0];
  final edgeHits = <Offset>[
    for (final angle in angles)
      _edgePoint(impact, impact + Offset(math.cos(angle), math.sin(angle)), safeSize),
  ];

  Offset pointOnRay(int spoke, double factor) {
    final edge = edgeHits[spoke];
    final jitter = factor >= 0.999
        ? Offset.zero
        : Offset(
            (rng.nextDouble() - 0.5) * 10,
            (rng.nextDouble() - 0.5) * 10,
          );
    final p = Offset.lerp(impact, edge, factor.clamp(0.0, 1.0))! + jitter;
    return Offset(
      p.dx.clamp(0.0, safeSize.width),
      p.dy.clamp(0.0, safeSize.height),
    );
  }

  final ringPoints = List.generate(
    ringFactors.length,
    (r) => List.generate(spokeCount, (s) {
      final wobble = r == ringFactors.length - 1
          ? 1.0
          : (ringFactors[r] + (rng.nextDouble() - 0.5) * 0.045);
      return pointOnRay(s, wobble);
    }),
  );

  int stageForRadius(double factor) {
    if (factor <= 0.24) return 1;
    if (factor <= 0.54) return 2;
    return 3;
  }

  final segments = <SignInShatterSegment>[];

  for (var s = 0; s < spokeCount; s++) {
    var prev = impact;
    var prevDist = 0.0;
    for (var r = 0; r < ringFactors.length; r++) {
      final next = ringPoints[r][s];
      final dist = (next - impact).distance;
      final stage = stageForRadius(ringFactors[r]);
      segments.add(SignInShatterSegment(
        points: _kink(prev, next, rng, 2),
        stage: stage,
        distance: (prevDist + dist) / 2,
      ));
      prev = next;
      prevDist = dist;
    }
  }

  for (var r = 0; r < ringFactors.length; r++) {
    final stage = stageForRadius(ringFactors[r]);
    for (var s = 0; s < spokeCount; s++) {
      final a = ringPoints[r][s];
      final b = ringPoints[r][(s + 1) % spokeCount];
      segments.add(SignInShatterSegment(
        points: _kink(a, b, rng, 2),
        stage: stage,
        distance: ((a - impact).distance + (b - impact).distance) / 2,
      ));
    }
  }

  // Hairline branches that only appear once the web fills the screen.
  for (var i = 0; i < 12; i++) {
    final spoke = rng.nextInt(spokeCount);
    final start = pointOnRay(spoke, 0.58 + rng.nextDouble() * 0.28);
    final angle = angles[spoke] + (rng.nextBool() ? 0.65 : -0.65);
    final end = start + Offset(math.cos(angle), math.sin(angle)) * (26 + rng.nextDouble() * 42);
    segments.add(SignInShatterSegment(
      points: _kink(start, end, rng, 1),
      stage: 3,
      distance: (start - impact).distance,
    ));
  }

  final shards = <SignInShatterShard>[];
  final inner = <Offset>[
    for (var s = 0; s < spokeCount; s++) ringPoints[0][s],
  ];
  shards.add(_shardFrom(inner, impact, maxReach, rng));

  for (var r = 0; r < ringFactors.length - 1; r++) {
    for (var s = 0; s < spokeCount; s++) {
      final next = (s + 1) % spokeCount;
      final verts = <Offset>[
        ringPoints[r][s],
        ringPoints[r + 1][s],
      ];
      if (r + 1 == ringFactors.length - 1) {
        verts.addAll(_cornersBetween(ringPoints[r + 1][s], ringPoints[r + 1][next], safeSize));
      }
      verts.addAll([ringPoints[r + 1][next], ringPoints[r][next]]);
      shards.add(_shardFrom(verts, impact, maxReach, rng));
    }
  }

  return SignInShatterNetwork(
    origin: impact,
    size: safeSize,
    segments: segments,
    shards: shards,
  );
}

SignInShatterShard _shardFrom(
  List<Offset> vertices,
  Offset origin,
  double maxReach,
  math.Random rng,
) {
  var cx = 0.0;
  var cy = 0.0;
  for (final v in vertices) {
    cx += v.dx;
    cy += v.dy;
  }
  final centroid = Offset(cx / vertices.length, cy / vertices.length);
  final dist = (centroid - origin).distance;
  final delay = (dist / (maxReach == 0 ? 1 : maxReach)).clamp(0.0, 1.0) * 0.22;
  return SignInShatterShard(
    vertices: vertices,
    centroid: centroid,
    spin: (rng.nextDouble() - 0.5) * 0.9,
    delay: delay,
  );
}

List<Offset> _kink(Offset a, Offset b, math.Random rng, int extra) {
  final points = <Offset>[a];
  for (var i = 1; i <= extra; i++) {
    final t = i / (extra + 1);
    final mid = Offset.lerp(a, b, t)!;
    final n = Offset(-(b.dy - a.dy), b.dx - a.dx);
    final len = n.distance == 0 ? 1.0 : n.distance;
    final jitter = (rng.nextDouble() - 0.5) * 7.0;
    points.add(mid + n / len * jitter);
  }
  points.add(b);
  return points;
}

double _maxReach(Offset origin, Size size) {
  final corners = [
    Offset.zero,
    Offset(size.width, 0),
    Offset(size.width, size.height),
    Offset(0, size.height),
  ];
  var max = 0.0;
  for (final c in corners) {
    max = math.max(max, (c - origin).distance);
  }
  return max;
}

/// Corners of [size] that sit on the boundary walking from [from] to [to].
List<Offset> _cornersBetween(Offset from, Offset to, Size size) {
  final corners = <Offset>[
    Offset.zero,
    Offset(size.width, 0),
    Offset(size.width, size.height),
    Offset(0, size.height),
  ];
  double edgePos(Offset p) {
    const eps = 1.2;
    if (p.dy <= eps) return p.dx;
    if (p.dx >= size.width - eps) return size.width + p.dy;
    if (p.dy >= size.height - eps) return size.width + size.height + (size.width - p.dx);
    return size.width + size.height + size.width + (size.height - p.dy);
  }

  final a = edgePos(from);
  final b = edgePos(to);
  final peri = 2 * (size.width + size.height);
  final out = <Offset>[];
  for (final c in corners) {
    final p = edgePos(c);
    final crosses = a < b ? (p > a && p < b) : (p > a || p < b);
    if (crosses && (b - a).abs() < peri) out.add(c);
  }
  out.sort((c1, c2) {
    var d1 = edgePos(c1) - a;
    var d2 = edgePos(c2) - a;
    if (d1 < 0) d1 += peri;
    if (d2 < 0) d2 += peri;
    return d1.compareTo(d2);
  });
  return out;
}

Offset _edgePoint(Offset origin, Offset through, Size size) {
  final dir = through - origin;
  if (dir.distance == 0) return through;
  var bestT = 1e9;
  void consider(double t) {
    if (t > 0.02 && t < bestT) bestT = t;
  }

  if (dir.dx != 0) {
    consider((0 - origin.dx) / dir.dx);
    consider((size.width - origin.dx) / dir.dx);
  }
  if (dir.dy != 0) {
    consider((0 - origin.dy) / dir.dy);
    consider((size.height - origin.dy) / dir.dy);
  }
  final hit = origin + dir * bestT;
  return Offset(
    hit.dx.clamp(0.0, size.width),
    hit.dy.clamp(0.0, size.height),
  );
}

/// Decaying micro-shake. [t] is 0–1 across the shake window.
Offset signInShatterShakeOffset(double t, double amplitude) {
  if (t <= 0 || t >= 1 || amplitude == 0) return Offset.zero;
  final decay = (1.0 - t) * (1.0 - t);
  return Offset(
    math.sin(t * math.pi * 10) * amplitude * decay,
    math.cos(t * math.pi * 8) * amplitude * 0.72 * decay,
  );
}
