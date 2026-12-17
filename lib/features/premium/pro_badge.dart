import 'package:flutter/material.dart';

/// The small «PRO» mark on Premium tools, effects and options, so it is
/// clear before tapping which ones need Premium.
class ProBadge extends StatelessWidget {
  const ProBadge({super.key, this.small = false});

  /// A tighter mark for icon-sized tiles.
  final bool small;

  static const _gold = [Color(0xFFFFC94A), Color(0xFFFF8A3D)];

  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.symmetric(
      horizontal: small ? 4 : 6,
      vertical: small ? 1 : 2,
    ),
    decoration: BoxDecoration(
      gradient: const LinearGradient(colors: _gold),
      borderRadius: BorderRadius.circular(6),
      boxShadow: const [
        BoxShadow(
          color: Color(0x33000000),
          blurRadius: 3,
          offset: Offset(0, 1),
        ),
      ],
    ),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: Text(
        'PRO',
        style: TextStyle(
          color: const Color(0xFF3A2100),
          fontSize: small ? 7.5 : 9,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.6,
          height: 1.2,
        ),
      ),
    ),
  );
}

/// [child] with a [ProBadge] in its top corner (the end side) when [pro].
class WithProBadge extends StatelessWidget {
  const WithProBadge({
    super.key,
    required this.pro,
    required this.child,
    this.small = true,
    this.inset = 2,
  });

  final bool pro;
  final Widget child;
  final bool small;
  final double inset;

  @override
  Widget build(BuildContext context) {
    if (!pro) return child;
    return Stack(
      // Sized exactly as [child] would be on its own.
      fit: StackFit.passthrough,
      clipBehavior: Clip.none,
      children: [
        child,
        PositionedDirectional(
          top: inset,
          end: inset,
          child: IgnorePointer(child: ProBadge(small: small)),
        ),
      ],
    );
  }
}
