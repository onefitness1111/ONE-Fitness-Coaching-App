import "package:flutter/material.dart";

import "../theme/app_colors.dart";
import "app_buttons.dart";

/// Shown when package assignments could not be read. Never a zero balance.
class SessionsLoadNotice extends StatelessWidget {
  const SessionsLoadNotice({super.key, required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.card,
        border: Border.all(color: AppColors.line),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            "Couldn't load your sessions",
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.txt),
          ),
          const SizedBox(height: 8),
          BtnGhost(
            onPressed: onRetry,
            child: const Text("Retry"),
          ),
        ],
      ),
    );
  }
}
