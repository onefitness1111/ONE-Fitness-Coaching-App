import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:onefitness/core/theme/app_colors.dart";
import "package:onefitness/core/utils/chat_channels.dart";
import "package:onefitness/core/widgets/chat_saved_notice.dart";

void main() {
  testWidgets("the chat footer names ONE Fitness | Coaching App", (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ChatSavedNotice())));
    expect(find.text("ONE Fitness | Coaching App can see this chat."), findsOneWidget);
    expect(find.text("ONE Fitness can see this chat."), findsNothing);
    expect(find.textContaining("Marketplace"), findsNothing);
  });

  for (final palette in [AppPalette.light, AppPalette.dark]) {
    testWidgets("the coaching app name wraps on a narrow ${palette == AppPalette.dark ? "dark" : "light"} phone", (tester) async {
      AppColors.apply(palette);
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            child: Column(
              children: [
                const ChatSavedNotice(),
                Text(kMarketplaceName, softWrap: true, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                Text("Call $kMarketplaceName", softWrap: true, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                Text("Texts aren't available for $kMarketplaceName.", softWrap: true, style: const TextStyle(fontSize: 11)),
              ],
            ),
          ),
        ),
      ));
      expect(tester.takeException(), isNull);
      expect(find.text(kMarketplaceName), findsOneWidget);
      expect(find.text("ONE Fitness | Coaching App can see this chat."), findsOneWidget);
    });
  }
}
