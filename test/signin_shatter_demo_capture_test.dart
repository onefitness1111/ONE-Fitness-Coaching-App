import "dart:io";
import "dart:ui" as ui;

import "package:flutter/material.dart";
import "package:flutter/rendering.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/motion/signin_shatter.dart";

Future<void> _loadDemoFonts() async {
  final fonts = Directory(
    "${Platform.environment["HOME"]}/sdk/flutter/bin/cache/artifacts/material_fonts",
  );
  Future<void> load(String family, String file) async {
    final bytes = await File("${fonts.path}/$file").readAsBytes();
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.view(bytes.buffer)));
    await loader.load();
  }

  if (!fonts.existsSync()) return;
  await load("Roboto", "Roboto-Regular.ttf");
  await load("Roboto", "Roboto-Medium.ttf");
}

/// Writes a 30fps PNG sequence of the real shatter widgets.
/// Run with WRITE_SHATTER_DEMO=1. Regular test runs skip this.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets("capture Face ID auto-crack and 3-tap shatter demo frames", (tester) async {
    if (Platform.environment["WRITE_SHATTER_DEMO"] != "1") {
      return;
    }
    await tester.runAsync(_loadDemoFonts);

    final dir = Directory("/tmp/signin-shatter-frames");
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);

    const size = Size(390, 844);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final demoKey = GlobalKey<SignInShatterDemoState>();
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(size: size),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          home: RepaintBoundary(
            key: const Key("demo-boundary"),
            child: SignInShatterDemo(key: demoKey),
          ),
        ),
      ),
    );

    var frame = 0;
    Future<void> snap() async {
      await tester.pump();
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const Key("demo-boundary")),
      );
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File(
        "${dir.path}/frame_${frame.toString().padLeft(4, "0")}.png",
      );
      await file.writeAsBytes(bytes!.buffer.asUint8List());
      frame += 1;
    }

    Future<void> play(Duration duration) async {
      const step = Duration(milliseconds: 33);
      var elapsed = Duration.zero;
      while (elapsed < duration) {
        await tester.pump(step);
        await tester.runAsync(snap);
        elapsed += step;
      }
    }

    // Face ID hands-free auto-crack.
    await tester.pump();
    await tester.runAsync(snap);
    await play(const Duration(milliseconds: 1400));
    await play(const Duration(milliseconds: 900));

    // Interactive 3-tap crack-to-shatter.
    demoKey.currentState!.replayTapPass();
    await tester.pump();
    await tester.runAsync(snap);
    await play(const Duration(milliseconds: 500));

    await tester.tapAt(const Offset(168, 310));
    await play(const Duration(milliseconds: 420));
    await tester.tapAt(const Offset(214, 388));
    await play(const Duration(milliseconds: 420));
    await tester.tapAt(const Offset(150, 270));
    await play(const Duration(milliseconds: 700));
    await play(const Duration(milliseconds: 900));

    expect(frame, greaterThan(60));
    File("/tmp/signin-shatter-frames/count.txt").writeAsStringSync("$frame");
  });
}
