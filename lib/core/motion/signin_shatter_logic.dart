import "dart:math" as math;
import "dart:ui";

import "package:flutter/foundation.dart";
import "package:shared_preferences/shared_preferences.dart";

/// How the shatter overlay is driven after a completed sign-in.
enum SignInShatterMode {
  /// Face ID / biometric: two cracks fire on their own.
  auto,

  /// Email, password, Apple, Google, or signup: two taps.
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

/// Pure 2-stage state machine. The overlay widget owns timing and paint.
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
      stage < 2;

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
    if (stage >= 2) return null;
    if (tapOrigin != null) origin = tapOrigin;
    stage += 1;
    phase = SignInShatterPhase.cracking;
    return stage;
  }

  void beginShatter() {
    if (reduceMotion) return;
    if (stage < 2) return;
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
    this.weight = 1,
  });

  final List<Offset> points;
  final int stage;

  /// Mean distance from the impact origin, used to taper stroke width.
  final double distance;

  /// Hairline vs medium fracture.
  final double weight;
}

/// A black polygon shard with a white fractured rim.
class SignInShatterShard {
  const SignInShatterShard({
    required this.vertices,
    required this.centroid,
    required this.spin,
    required this.delay,
    this.sheen = 0.4,
  });

  final List<Offset> vertices;
  final Offset centroid;
  final double spin;

  /// 0–0.28 of the shatter timeline. Outer shards leave first.
  final double delay;

  /// Specular catch, 0–1. Higher shards read as brighter glass facets.
  final double sheen;
}

/// Precomputed spiderweb and shard mesh for one impact origin and size.
class SignInShatterNetwork {
  const SignInShatterNetwork({
    required this.origin,
    required this.size,
    required this.segments,
    required this.shards,
    required this.microShards,
  });

  final Offset origin;
  final Size size;
  final List<SignInShatterSegment> segments;
  final List<SignInShatterShard> shards;
  final List<SignInShatterShard> microShards;

  Iterable<SignInShatterSegment> segmentsForStage(int stage) =>
      segments.where((s) => s.stage <= stage);
}

/// Builds a deterministic tempered-glass fracture from [origin] across [size].
///
/// Stage 1 is the heavy spiderweb: pulverized core, tight rings, jagged
/// branches to every edge. Stage 2 densifies that web into reflective
/// glass panes that then shatter.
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
  const spokeCount = 16;
  final angles = <double>[];
  for (var i = 0; i < spokeCount; i++) {
    final base = (i / spokeCount) * math.pi * 2;
    angles.add(base + (rng.nextDouble() - 0.5) * 0.42);
  }

  final rays = <List<Offset>>[];
  for (var s = 0; s < spokeCount; s++) {
    final edge = _edgePoint(
      impact,
      impact + Offset(math.cos(angles[s]), math.sin(angles[s])),
      safeSize,
    );
    rays.add(_jaggedRay(impact, angles[s], edge, safeSize, rng));
  }

  Offset pointOnRay(int spoke, double factor) {
    final pts = rays[spoke];
    if (pts.length < 2) return pts.first;
    final target = factor.clamp(0.0, 1.0) * (pts.length - 1);
    final i = target.floor().clamp(0, pts.length - 2);
    final t = target - i;
    return Offset.lerp(pts[i], pts[i + 1], t)!;
  }

  final segments = <SignInShatterSegment>[];

  void addSeg(List<Offset> points, int stage, {double weight = 1}) {
    if (points.length < 2) return;
    var dist = 0.0;
    for (final p in points) {
      dist += (p - impact).distance;
    }
    segments.add(SignInShatterSegment(
      points: points,
      stage: stage,
      distance: dist / points.length,
      weight: weight,
    ));
  }

  // Primary jagged fractures running to the screen edges.
  for (var s = 0; s < spokeCount; s++) {
    addSeg(rays[s], 1, weight: 1.15);
  }

  // Tight concentric bullseye rings around the pulverized core.
  const bullseye = <double>[0.035, 0.06, 0.09, 0.13, 0.18];
  for (final factor in bullseye) {
    final ring = <Offset>[
      for (var s = 0; s < spokeCount; s++)
        pointOnRay(s, factor + (rng.nextDouble() - 0.5) * 0.012),
    ];
    for (var s = 0; s < spokeCount; s++) {
      addSeg(_kink(ring[s], ring[(s + 1) % spokeCount], rng, 1), 1, weight: 0.85);
    }
  }

  // Pulverized micro-fracture star at the impact.
  for (var i = 0; i < 28; i++) {
    final angle = rng.nextDouble() * math.pi * 2;
    final len = 6 + rng.nextDouble() * 22;
    final end = impact + Offset(math.cos(angle), math.sin(angle)) * len;
    addSeg(_kink(impact, end, rng, 1), 1, weight: 0.55);
  }

  // Organic branching forks and irregular cross-cracks. Not wheel spokes.
  for (var s = 0; s < spokeCount; s++) {
    final forks = 2 + rng.nextInt(3);
    for (var f = 0; f < forks; f++) {
      final start = pointOnRay(s, 0.22 + rng.nextDouble() * 0.62);
      final heading = angles[s] + (rng.nextBool() ? 1 : -1) * (0.45 + rng.nextDouble() * 0.7);
      final len = 36 + rng.nextDouble() * 110;
      var end = start + Offset(math.cos(heading), math.sin(heading)) * len;
      end = Offset(end.dx.clamp(0, safeSize.width), end.dy.clamp(0, safeSize.height));
      addSeg(_kink(start, end, rng, 2), 1, weight: 0.7);
      if (rng.nextDouble() < 0.55) {
        final mid = Offset.lerp(start, end, 0.45 + rng.nextDouble() * 0.3)!;
        final side = heading + (rng.nextBool() ? 0.8 : -0.8);
        var tip = mid + Offset(math.cos(side), math.sin(side)) * (18 + rng.nextDouble() * 40);
        tip = Offset(tip.dx.clamp(0, safeSize.width), tip.dy.clamp(0, safeSize.height));
        addSeg(_kink(mid, tip, rng, 1), 1, weight: 0.5);
      }
    }
  }

  // Sparse irregular cross-cracks so the web forms real glass panes.
  for (var s = 0; s < spokeCount; s++) {
    final next = (s + 1) % spokeCount;
    final hops = 2 + rng.nextInt(3);
    for (var h = 0; h < hops; h++) {
      final t = 0.28 + rng.nextDouble() * 0.62;
      final a = pointOnRay(s, t + (rng.nextDouble() - 0.5) * 0.08);
      final b = pointOnRay(next, t + (rng.nextDouble() - 0.5) * 0.1);
      addSeg(_kink(a, b, rng, 2), 1, weight: 0.65);
    }
  }

  // Stage 2: catastrophic denser shatter across the whole pane.
  for (var s = 0; s < spokeCount; s++) {
    final extra = 3 + rng.nextInt(3);
    for (var f = 0; f < extra; f++) {
      final start = pointOnRay(s, 0.12 + rng.nextDouble() * 0.8);
      final heading = rng.nextDouble() * math.pi * 2;
      final len = 28 + rng.nextDouble() * 140;
      var end = start + Offset(math.cos(heading), math.sin(heading)) * len;
      end = Offset(end.dx.clamp(0, safeSize.width), end.dy.clamp(0, safeSize.height));
      addSeg(_kink(start, end, rng, 2), 2, weight: 0.9);
    }
  }
  for (var i = 0; i < 36; i++) {
    final angle = rng.nextDouble() * math.pi * 2;
    final len = 10 + rng.nextDouble() * 34;
    final end = impact + Offset(math.cos(angle), math.sin(angle)) * len;
    addSeg(_kink(impact, end, rng, 1), 2, weight: 0.7);
  }
  for (var i = 0; i < 22; i++) {
    final x = rng.nextDouble() * safeSize.width;
    final y = rng.nextDouble() * safeSize.height;
    final start = Offset(x, y);
    final angle = rng.nextDouble() * math.pi * 2;
    final end = start + Offset(math.cos(angle), math.sin(angle)) * (16 + rng.nextDouble() * 48);
    addSeg(
      _kink(
        start,
        Offset(end.dx.clamp(0, safeSize.width), end.dy.clamp(0, safeSize.height)),
        rng,
        1,
      ),
      2,
      weight: 0.45,
    );
  }

  // Shard mesh for the stage-2 facets and the break-apart.
  const ringFactors = <double>[0.08, 0.18, 0.32, 0.48, 0.66, 0.84, 1.0];
  final ringPoints = List.generate(
    ringFactors.length,
    (r) => List.generate(spokeCount, (s) {
      final wobble = r == ringFactors.length - 1
          ? 1.0
          : (ringFactors[r] + (rng.nextDouble() - 0.5) * 0.05);
      return pointOnRay(s, wobble);
    }),
  );

  final shards = <SignInShatterShard>[];
  shards.add(_shardFrom(
    [for (var s = 0; s < spokeCount; s++) ringPoints[0][s]],
    impact,
    maxReach,
    rng,
  ));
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
      // Split some panes into two triangles so facets read as tempered glass.
      if (rng.nextDouble() < 0.55 && verts.length >= 4) {
        shards.add(_shardFrom([verts[0], verts[1], verts[2]], impact, maxReach, rng));
        shards.add(_shardFrom([verts[0], verts[2], verts[verts.length - 1]], impact, maxReach, rng));
      } else {
        shards.add(_shardFrom(verts, impact, maxReach, rng));
      }
    }
  }

  final microShards = <SignInShatterShard>[];
  for (var i = 0; i < 26; i++) {
    final spoke = rng.nextInt(spokeCount);
    final c = pointOnRay(spoke, 0.2 + rng.nextDouble() * 0.75);
    final a = 7 + rng.nextDouble() * 16;
    microShards.add(_shardFrom(
      [
        c,
        c + Offset(a, rng.nextDouble() * 6 - 3),
        c + Offset(rng.nextDouble() * 8 - 4, a * 0.8),
      ],
      impact,
      maxReach,
      rng,
    ));
  }

  return SignInShatterNetwork(
    origin: impact,
    size: safeSize,
    segments: segments,
    shards: shards,
    microShards: microShards,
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
    spin: (rng.nextDouble() - 0.5) * 1.05,
    delay: delay,
    sheen: 0.18 + rng.nextDouble() * 0.82,
  );
}

List<Offset> _jaggedRay(
  Offset origin,
  double angle,
  Offset edge,
  Size size,
  math.Random rng,
) {
  final points = <Offset>[origin];
  var current = origin;
  var heading = angle;
  final total = (edge - origin).distance;
  var traveled = 0.0;
  while (traveled < total - 10) {
    heading += (rng.nextDouble() - 0.5) * 0.34;
    // Ease heading back toward the edge so the crack still exits the screen.
    final toEdge = edge - current;
    final desired = math.atan2(toEdge.dy, toEdge.dx);
    heading = heading * 0.72 + desired * 0.28;
    final step = 16 + rng.nextDouble() * 26;
    current = current + Offset(math.cos(heading), math.sin(heading)) * step;
    traveled += step;
    points.add(Offset(
      current.dx.clamp(0.0, size.width),
      current.dy.clamp(0.0, size.height),
    ));
  }
  points.add(edge);
  return points;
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
