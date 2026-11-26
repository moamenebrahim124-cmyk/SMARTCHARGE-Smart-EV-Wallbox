import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/tokens.dart';
import '../../l10n/l10n.dart';
import '../../models/system_event.dart';
import '../../state/app_settings.dart';
import '../../state/wallbox_controller.dart';
import '../charger/charger_screen.dart';
import '../cost/cost_screen.dart';
import '../dashboard/dashboard_screen.dart';
import '../simulator/simulation_banner.dart';
import '../twin/twin_screen.dart';
import '../sessions/sessions_screen.dart';
import '../settings/settings_screen.dart';

enum AppTab {
  dashboard('Charging', Icons.bolt_outlined, Icons.bolt_rounded),
  twin('Twin', Icons.view_in_ar_outlined, Icons.view_in_ar_rounded),
  sessions('Sessions', Icons.history_rounded, Icons.history_rounded),
  cost('Cost', Icons.payments_outlined, Icons.payments_rounded),
  charger('Charger', Icons.ev_station_outlined, Icons.ev_station_rounded),
  settings('Settings', Icons.tune_outlined, Icons.tune_rounded);

  const AppTab(this.label, this.icon, this.activeIcon);
  final String label;
  final IconData icon;
  final IconData activeIcon;
}

/// Lets any screen switch tabs (e.g. "View diagnostics" → Charger).
class ShellScope extends InheritedWidget {
  const ShellScope({super.key, required this.tab, required super.child});
  final ValueNotifier<AppTab> tab;

  static ValueNotifier<AppTab> of(BuildContext context) => context.getInheritedWidgetOfExactType<ShellScope>()!.tab;

  @override
  bool updateShouldNotify(ShellScope old) => false;
}

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final _tab = ValueNotifier(AppTab.dashboard);
  StreamSubscription<AppAlert>? _alerts;
  StreamSubscription<AppAlert>? _costAlerts;

  static const _pages = [DashboardScreen(), TwinScreen(), SessionsScreen(), CostScreen(), ChargerScreen(), SettingsScreen()];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _alerts ??= context.wallbox.alerts.listen(_showAlert);
    _costAlerts ??= context.cost.alerts.listen(_showAlert);
  }

  @override
  void dispose() {
    _alerts?.cancel();
    _costAlerts?.cancel();
    _tab.dispose();
    super.dispose();
  }

  void _showAlert(AppAlert a) {
    if (!mounted) return;
    final p = context.palette;
    final color = switch (a.severity) {
      EventSeverity.critical => p.critical,
      EventSeverity.warning => p.warning,
      EventSeverity.success => p.positive,
      EventSeverity.info => p.accent,
    };
    if (context.settings.haptics && a.severity == EventSeverity.critical) HapticFeedback.heavyImpact();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        duration: const Duration(seconds: 4),
        content: Row(
          children: [
            Container(width: 3, height: 34, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
            const SizedBox(width: Space.md),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(context.trs(a.title), style: TextStyle(fontWeight: FontWeight.w700, color: p.textPrimary)),
                  const SizedBox(height: 2),
                  Text(context.trs(a.message), style: TextStyle(fontSize: 12.5, color: p.textSecondary)),
                ],
              ),
            ),
          ],
        ),
      ));
  }

  @override
  Widget build(BuildContext context) {
    return ShellScope(
      tab: _tab,
      child: ValueListenableBuilder<AppTab>(
        valueListenable: _tab,
        builder: (context, tab, _) => PopScope(
          canPop: tab == AppTab.dashboard,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _tab.value = AppTab.dashboard;
          },
          child: Scaffold(
            body: ListenableBuilder(
              listenable: context.settings,
              builder: (context, child) {
                if (context.settings.connectionMode != ConnectionMode.simulator) return child!;
                // Persistent marker on every tab while the virtual wallbox is attached.
                return Column(children: [
                  const SimulationModeBanner(),
                  Expanded(child: MediaQuery.removePadding(context: context, removeTop: true, child: child!)),
                ]);
              },
              child: Stack(
                fit: StackFit.expand,
                children: [
                  for (final t in AppTab.values)
                    _TabPage(active: t == tab, child: _pages[t.index]),
                ],
              ),
            ),
            bottomNavigationBar: _BottomNav(current: tab, onSelect: (t) => _tab.value = t),
          ),
        ),
      ),
    );
  }
}

/// Keeps every tab alive (scroll position, chart history) but pauses
/// animations of hidden tabs and cross-fades on switch.
class _TabPage extends StatelessWidget {
  const _TabPage({required this.active, required this.child});
  final bool active;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // The fade must sit outside TickerMode, or hiding a tab would also
    // freeze its own fade-out animation.
    return IgnorePointer(
      ignoring: !active,
      child: AnimatedOpacity(
        opacity: active ? 1 : 0,
        duration: Motion.fast,
        curve: Motion.standard,
        child: TickerMode(
          enabled: active,
          child: ExcludeSemantics(excluding: !active, child: child),
        ),
      ),
    );
  }
}

class _BottomNav extends StatelessWidget {
  const _BottomNav({required this.current, required this.onSelect});
  final AppTab current;
  final ValueChanged<AppTab> onSelect;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: p.surface,
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 66,
          child: Row(
            children: [
              for (final t in AppTab.values)
                Expanded(
                  child: Semantics(
                    selected: t == current,
                    button: true,
                    label: context.tr('tab.${t.name}'),
                    excludeSemantics: true,
                    child: InkResponse(
                      onTap: () {
                        if (t != current) HapticFeedback.selectionClick();
                        onSelect(t);
                      },
                      radius: 40,
                      child: _NavItem(tab: t, active: t == current),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({required this.tab, required this.active});
  final AppTab tab;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final color = active ? p.accent : p.textTertiary;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        AnimatedContainer(
          duration: Motion.base,
          curve: Motion.emphasized,
          width: active ? 52 : 32,
          height: 30,
          decoration: BoxDecoration(
            color: active ? p.accent.withValues(alpha: 0.12) : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.pill),
          ),
          child: AnimatedSwitcher(
            duration: Motion.fast,
            child: Icon(active ? tab.activeIcon : tab.icon, key: ValueKey(active), color: color, size: 22),
          ),
        ),
        const SizedBox(height: 4),
        AnimatedDefaultTextStyle(
          duration: Motion.fast,
          // Merged with the theme so the app font (with Arabic glyphs) is kept.
          style: Theme.of(context).textTheme.labelSmall!.merge(TextStyle(fontSize: 10.5, fontWeight: active ? FontWeight.w700 : FontWeight.w500, color: active ? p.textPrimary : p.textTertiary, letterSpacing: 0.3)),
          child: Text(context.tr('tab.${tab.name}')),
        ),
      ],
    );
  }
}
