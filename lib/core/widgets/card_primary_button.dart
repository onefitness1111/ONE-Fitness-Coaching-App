import "package:flutter/material.dart";

import "../motion/motion.dart";
import "../motion/tactile_press.dart";
import "../session/login_prompts.dart";
import "../theme/app_colors.dart";
import "../theme/app_theme.dart";

/// Black-and-white primary action for the session and renewal cards.
/// The shared gold button stays unchanged.
class CardPrimaryButton extends StatelessWidget {
  const CardPrimaryButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.full = false,
  });

  final VoidCallback? onPressed;
  final Widget child;
  final bool full;

  @override
  Widget build(BuildContext context) {
    final font = DefaultTextStyle.of(context).style.fontFamily;
    final button = ElevatedButton(
      onPressed: onPressed == null
          ? null
          : () {
              if (LoginPrompts.claim()) return;
              motionHapticLight(context);
              onPressed!();
            },
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.txt,
        foregroundColor: AppColors.bg,
        disabledBackgroundColor: AppColors.txt.withValues(alpha: 0.4),
        disabledForegroundColor: AppColors.bg.withValues(alpha: 0.7),
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: TextStyle(fontFamily: font, fontWeight: FontWeight.w700, fontSize: 14),
      ).copyWith(overlayColor: AppTheme.pressedOverlay(AppColors.pressOverlay)),
      child: child,
    );
    final scaled = TactilePress.button(child: button);
    return full ? SizedBox(width: double.infinity, child: scaled) : scaled;
  }
}
