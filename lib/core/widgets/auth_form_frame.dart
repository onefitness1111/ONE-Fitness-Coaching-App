import "package:flutter/material.dart";

/// Desktop signup and coach-application forms stay in a readable column
/// instead of stretching across the window.
class AuthFormFrame extends StatelessWidget {
  const AuthFormFrame({super.key, required this.child});

  final Widget child;

  static const maxWidth = 560.0;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}

class AuthFormSection extends StatelessWidget {
  const AuthFormSection({super.key, required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
  }
}
