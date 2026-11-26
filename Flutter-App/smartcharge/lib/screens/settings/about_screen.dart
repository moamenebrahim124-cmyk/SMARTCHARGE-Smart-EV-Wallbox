import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../screens/simulator/simulation_banner.dart';
import '../../state/app_settings.dart';
import '../../core/di/app_scope.dart';

import '../../core/constants/brand.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../widgets/brand/brand_mark.dart';
import '../../widgets/common/surfaces.dart';

/// About the app, or (projectInfo) a plain-language project overview.
class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key, this.projectInfo = false});

  final bool projectInfo;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final text = Theme.of(context).textTheme;
    Widget para(String s) => Padding(
      padding: const EdgeInsets.only(bottom: Space.md),
      child: Text(s, style: text.bodyMedium),
    );
    Widget spec(String k, String v) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 130, child: Text(k, style: text.bodySmall)),
          Expanded(
            child: Text(v, style: text.bodyMedium!.copyWith(color: p.textPrimary)),
          ),
        ],
      ),
    );

    return Scaffold(
      appBar: AppBar(title: Text(projectInfo ? context.trs('Project information') : 'About')),
      body: SimulationBannerBody(show: context.settings.connectionMode == ConnectionMode.simulator, child: ListView(
        padding: const EdgeInsets.fromLTRB(Space.gutter, Space.sm, Space.gutter, Space.xxxl),
        children: [
          Center(child: const BrandMark(size: 64)),
          const SizedBox(height: Space.lg),
          const Center(child: Wordmark(fontSize: 18)),
          const SizedBox(height: Space.xs),
          Center(child: Text('${Brand.tagline} · v${Brand.appVersion}', style: text.bodySmall)),
          if (!projectInfo) ...[
            const SectionHeader('The app'),
            para(
              '${Brand.displayName} is the monitoring and control interface for a single-phase AC smart wallbox '
              'built around an ESP32. The wallbox measures, decides and switches; the app shows what the wallbox '
              'reports and sends requests to it over local Wi-Fi.',
            ),
            para(
              'The app does not implement electrical protection and makes no certification claims. Protection is '
              'provided by the installation (MCB) and by the wallbox firmware’s own supervision.',
            ),
          ] else ...[
            const SectionHeader('Overview'),
            para(
              'Graduation project: a prototype smart EV wall box charger for single-phase 230 VAC. '
              'An ESP32 authenticates users by RFID, measures voltage and current, computes power and energy, '
              'and drives a relay that switches the coil of a 25 A contactor feeding the EV outlet.',
            ),
            const SectionHeader('Charging power path'),
            AppCard(
              child: Column(
                children: [
                  spec(context.trs('Source'), context.trs('Household 230 VAC (the only EV energy source)')),
                  spec(context.trs('Protection'), context.trs('MCB bticino FA811C25 (1P, C25) + RCCB A60L (2P, 30 mA)')),
                  spec(context.trs('Switching'), context.trs('25 A AC contactor; coil driven via relay module')),
                  spec(context.trs('Output'), context.trs('EV charging outlet')),
                ],
              ),
            ),
            const SectionHeader('Control electronics'),
            AppCard(
              child: Column(
                children: [
                  spec(context.trs('Supply'), context.trs('Isolated AC/DC power supply')),
                  spec(context.trs('Controller'), context.trs('ESP32 (measurement & control authority)')),
                  spec(context.trs('Interface'), context.trs('3.5" TFT display, RFID reader')),
                  spec(context.trs('Backup'), context.trs('Battery for low-voltage electronics only — never the EV outlet')),
                ],
              ),
            ),
            const SectionHeader('Measurement'),
            AppCard(
              child: Column(
                children: [
                  spec('Voltage', 'ZMPT101B voltage transformer module → conditioned waveform'),
                  spec('Current', 'SCT-013 current transformer (variant configurable)'),
                  spec('Processing', 'ESP32 ADC sampling; RMS, active power P = mean(v·i), PF, frequency, energy ∫P dt'),
                ],
              ),
            ),
            const SectionHeader('Communication'),
            AppCard(
              child: Column(
                children: [
                  spec('Link', 'Local Wi-Fi, no cloud'),
                  spec('Protocol', 'JSON over WebSocket (HTTP polling fallback), versioned v1'),
                ],
              ),
            ),
          ],
          const SizedBox(height: Space.xl),
          Text('© ${DateTime.now().year} ${Brand.displayName}', textAlign: TextAlign.center, style: AppType.overline(p)),
        ],
      )),
    );
  }
}
