import 'package:flutter/material.dart';

import '../../core/constants/brand.dart';
import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/tokens.dart';
import '../../widgets/brand/brand_mark.dart';
import '../welcome/welcome_screen.dart';

/// Mark draws on → an electrical pulse travels the ring → bolt lights →
/// wordmark and tagline settle in. ~2.2 s, then fades to Welcome.
/// The wallbox connection starts in parallel so no time is wasted.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));

  Animation<double> _interval(double a, double b, [Curve curve = Curves.easeOutCubic]) =>
      CurvedAnimation(parent: _c, curve: Interval(a, b, curve: curve));

  late final _draw = _interval(0.0, 0.32);
  late final _pulse = _interval(0.28, 0.66, Curves.easeInOutSine);
  late final _bolt = _interval(0.50, 0.66);
  late final _word = _interval(0.60, 0.82);
  late final _tag = _interval(0.70, 0.92);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => context.services.connect());
    _c.forward().whenComplete(_next);
  }

  void _next() {
    if (!mounted) return;
    Navigator.of(context).pushReplacement(PageRouteBuilder<void>(
      transitionDuration: Motion.slow,
      pageBuilder: (_, _, _) => const WelcomeScreen(),
      transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
    ));
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Scaffold(
      backgroundColor: p.background,
      body: Center(
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              BrandMark(
                size: 96,
                draw: _draw.value,
                pulse: _pulse.value > 0 && _pulse.value < 1 ? _pulse.value : null,
                bolt: _bolt.value,
              ),
              const SizedBox(height: Space.xxl + 4),
              Opacity(
                opacity: _word.value,
                child: Transform.translate(
                  offset: Offset(0, 8 * (1 - _word.value)),
                  child: const Wordmark(fontSize: 22),
                ),
              ),
              const SizedBox(height: Space.sm),
              Opacity(
                opacity: _tag.value,
                child: Text(
                  Brand.tagline,
                  style: TextStyle(fontSize: 13, letterSpacing: 2.2, color: p.textSecondary, fontWeight: FontWeight.w400),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
