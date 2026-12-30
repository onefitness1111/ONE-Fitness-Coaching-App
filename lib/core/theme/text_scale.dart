import "package:flutter/material.dart";

/// Body text follows the device Dynamic Type setting, including iOS
/// Accessibility sizes. Layouts wrap, scroll, or grow instead of clipping.
const double kAppMinTextScale = 1.0;

/// Tiny chrome — bottom-nav labels, day pills, dense badges — can grow,
/// but not so far that a fixed-width control becomes unreadable.
const double kChromeMaxTextScale = 1.3;

/// True when body text is meaningfully larger than the default 1.0x size.
bool isLargeText(BuildContext context) {
  return MediaQuery.textScalerOf(context).scale(14) / 14 > 1.15;
}

/// Kept so older call sites still compile. Body text is no longer capped.
TextScaler clampAppTextScaler(TextScaler scaler) => scaler;

/// Compact chrome scaler: never larger than [kChromeMaxTextScale].
TextScaler clampChromeTextScaler(BuildContext context) {
  return MediaQuery.textScalerOf(context).clamp(
    maxScaleFactor: kChromeMaxTextScale,
  );
}

/// Body text uses the ambient scaler unchanged.
Widget clampAppMediaQuery(BuildContext context, Widget child) => child;

/// Rebuilds [child] with compact-chrome text scaling.
Widget clampChromeMediaQuery(BuildContext context, Widget child) {
  return MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: clampChromeTextScaler(context)),
    child: child,
  );
}

/// One-line label that shrinks to fit instead of wrapping mid-word.
class FittedChromeLabel extends StatelessWidget {
  const FittedChromeLabel(
    this.text, {
    super.key,
    required this.style,
    this.textAlign = TextAlign.center,
  });

  final String text;
  final TextStyle style;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) {
    return clampChromeMediaQuery(
      context,
      FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          text,
          maxLines: 1,
          softWrap: false,
          textAlign: textAlign,
          style: style,
        ),
      ),
    );
  }
}

/// Title on the left, badge or status on the right. At large text sizes the
/// trailing piece stacks under the title so the name can wrap on word
/// boundaries instead of truncating.
class AdaptiveTitleTrail extends StatelessWidget {
  const AdaptiveTitleTrail({
    super.key,
    required this.title,
    required this.trail,
    this.gap = 8,
    this.crossAxisAlignment = CrossAxisAlignment.start,
  });

  final Widget title;
  final Widget trail;
  final double gap;
  final CrossAxisAlignment crossAxisAlignment;

  @override
  Widget build(BuildContext context) {
    if (isLargeText(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          title,
          SizedBox(height: gap),
          trail,
        ],
      );
    }
    return Row(
      crossAxisAlignment: crossAxisAlignment,
      children: [
        Expanded(child: title),
        SizedBox(width: gap),
        trail,
      ],
    );
  }
}
