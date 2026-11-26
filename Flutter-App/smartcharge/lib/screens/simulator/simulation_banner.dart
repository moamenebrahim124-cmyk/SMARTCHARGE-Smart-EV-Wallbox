import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';

/// Persistent, unmistakable marker shown whenever the app runs on the
/// virtual wallbox (app shell top and the Simulator screen).
class SimulationModeBanner extends StatelessWidget {
  const SimulationModeBanner({super.key, this.safeTop = true});

  static const text = 'SIMULATION MODE — NO REAL HARDWARE CONTROL';
  static const color = Color(0xFF7A3FF2);

  /// Pad for the status bar (when the banner is the topmost widget).
  final bool safeTop;

  @override
  Widget build(BuildContext context) {
    // The English line is always shown (safety marker); Arabic adds its own line.
    final ar = context.lang == AppLanguage.ar;
    final bar = Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      color: color,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.science_rounded, size: 15, color: Colors.white),
          const SizedBox(width: 6),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (ar)
                  Text(
                    L10n.t(AppLanguage.ar, 'sim.banner'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800),
                  ),
                const Text(
                  text,
                  key: Key('simulation-mode-banner'),
                  textAlign: TextAlign.center,
                  textDirection: TextDirection.ltr,
                  style: TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: 0.8),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return Semantics(
      container: true,
      label: text,
      child: Material(color: color, child: safeTop ? SafeArea(bottom: false, child: bar) : bar),
    );
  }
}

/// Page body with the simulation banner on top when [show] (sub-pages pushed
/// over the shell, Run 5 visual QA: the banner must stay visible everywhere).
class SimulationBannerBody extends StatelessWidget {
  const SimulationBannerBody({super.key, required this.show, required this.child});
  final bool show;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      show ? Column(children: [const SimulationModeBanner(safeTop: false), Expanded(child: child)]) : child;
}
