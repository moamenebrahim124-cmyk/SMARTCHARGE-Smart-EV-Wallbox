import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/tokens.dart';
import '../../edge_ai/anomaly_feed.dart';
import '../../edge_ai/anomaly_status.dart';
import '../../forecast/monthly_forecast.dart';
import '../../widgets/common/data_badge.dart';
import '../../widgets/common/surfaces.dart';
import '../simulator/simulation_banner.dart';

/// Edge-AI anomaly detection (advisory) + monthly consumption forecast +
/// data sources. Read-only: nothing on this screen sends a command.
class EdgeAiScreen extends StatefulWidget {
  const EdgeAiScreen({super.key, required this.feed, required this.simulation, this.forecast});

  final AnomalyFeed feed;

  /// App runs on the virtual wallbox: persistent SIMULATION MODE banner and the
  /// SIM replay as default source.
  final bool simulation;

  /// Month-end forecast for the current billing period (null = not available).
  final MonthlyForecast? Function()? forecast;

  @override
  State<EdgeAiScreen> createState() => _EdgeAiScreenState();
}

class _EdgeAiScreenState extends State<EdgeAiScreen> {
  @override
  void initState() {
    super.initState();
    if (widget.simulation) {
      widget.feed.setMode(AnomalyFeedMode.simReplay);
    } else {
      widget.feed.setMode(AnomalyFeedMode.device);
    }
  }

  @override
  void dispose() {
    widget.feed.stopReplay();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: Column(children: [
        if (widget.simulation) const SimulationModeBanner(),
        Expanded(
          child: SafeArea(
            top: !widget.simulation,
            child: AnimatedBuilder(
              animation: widget.feed,
              builder: (context, _) => ListView(
                padding: const EdgeInsets.fromLTRB(Space.gutter, Space.sm, Space.gutter, Space.huge),
                children: [
                  Row(children: [
                    IconButton(onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.arrow_back_rounded)),
                    Expanded(child: Text(context.trs('Edge AI'), style: text.titleLarge)),
                  ]),
                  _AnomalySection(feed: widget.feed, simulation: widget.simulation),
                  const SectionHeader('Monthly forecast'),
                  _ForecastCard(forecast: widget.forecast?.call()),
                  const SectionHeader('Data sources & credits'),
                  const _CreditsCard(),
                ],
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

class _AnomalySection extends StatelessWidget {
  const _AnomalySection({required this.feed, required this.simulation});
  final AnomalyFeed feed;
  final bool simulation;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final text = Theme.of(context).textTheme;
    final s = feed.current;
    final deviceMode = feed.mode == AnomalyFeedMode.device;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SectionHeader('Anomaly detection (advisory)'),
      AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final l in s?.labels ?? const [anomalyModelLabel])
              DataBadge(l, key: Key('edge-badge-$l'), color: l == 'SIMULATED' ? const Color(0xFFB98BFF) : (l == 'UNCALIBRATED' ? p.warning : p.accent)),
            DataBadge(context.trs('ADVISORY'), color: p.neutral, tooltip: 'Does not replace the hardware protection or the safety state machine'),
          ]),
          const SizedBox(height: Space.md),
          if (!simulation)
            SegmentedButton<AnomalyFeedMode>(
              key: const Key('edge-source'),
              segments: const [
                ButtonSegment(value: AnomalyFeedMode.device, label: Text('Wallbox')),
                ButtonSegment(value: AnomalyFeedMode.simReplay, label: Text('SIM replay')),
              ],
              selected: {feed.mode},
              onSelectionChanged: (v) => feed.setMode(v.first),
            ),
          if (!deviceMode)
            Row(children: [
              Expanded(
                child: Text(
                  'Replay of the SIM test stream (${AnomalyFeed.replayFrames} s) — the same stream the ESP32 SIM source plays.',
                  style: text.bodySmall,
                ),
              ),
              TextButton.icon(
                key: const Key('edge-replay'),
                onPressed: () => feed.replaying ? feed.stopReplay() : feed.startReplay(period: const Duration(milliseconds: 100)),
                icon: Icon(feed.replaying ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 18),
                label: Text(feed.replaying ? 'Pause' : context.trs('Play 10×')),
              ),
            ]),
          if (deviceMode && s == null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.md),
              child: Text('The wallbox does not report the anomaly block (firmware without the Run 3 module, or not connected).',
                  key: const Key('edge-no-device-data'), style: text.bodySmall),
            ),
          const SizedBox(height: Space.sm),
          SizedBox(
            height: 110,
            child: CustomPaint(
              key: const Key('edge-score-chart'),
              painter: _ScoreChart(feed.scores, feed.warnHistory, p),
              size: Size.infinite,
            ),
          ),
          Text('ML score / threshold (line = 1.0, anomalous above). Last ${feed.historyLength} s.', style: text.bodySmall),
          if (s != null) ...[
            const SizedBox(height: Space.md),
            Row(children: [
              Icon(s.warn ? Icons.warning_amber_rounded : Icons.check_circle_outline_rounded,
                  color: s.warn ? p.warning : p.positive, size: 20),
              const SizedBox(width: Space.sm),
              Expanded(
                child: Text(
                  s.warn ? 'Warning: ${s.anomalyClass.label}' : (s.anomalyClass == AnomalyClass.normal ? 'Normal' : s.anomalyClass.label),
                  key: const Key('edge-class'),
                  style: text.titleMedium,
                ),
              ),
              Text('score ${s.score.toStringAsFixed(2)}', style: text.bodySmall),
            ]),
            if (s.simExpected != null)
              Text('Replayed frame is labelled: ${s.simExpected!.label} (synthetic ground truth)', style: text.bodySmall),
            const SizedBox(height: Space.sm),
            Wrap(spacing: 6, runSpacing: 6, children: [
              if (s.flags.isEmpty) Text('No rule flags', style: text.bodySmall),
              for (final f in s.flags) Chip(label: Text(f, style: const TextStyle(fontSize: 11)), visualDensity: VisualDensity.compact),
            ]),
            const SizedBox(height: Space.sm),
            Text(
              'Warns after 5 consecutive anomalous seconds. Auto-pause: ${s.autoPause ? 'ON (via the safety state machine)' : context.trs('OFF')}.',
              style: text.bodySmall,
            ),
          ],
          const SizedBox(height: Space.sm),
          Text(
            'Normal behaviour learned from public data of another household (UCI) and synthetic EV sessions; '
            'anomalies are synthetic. Not validated against real electrical faults or this project\'s sensors. '
            'The detector is advisory and does not replace the MCB, RCCB, VA-Protector or emergency stop.',
            key: const Key('edge-disclaimer'),
            style: text.bodySmall,
          ),
        ]),
      ),
    ]);
  }
}

class _ScoreChart extends CustomPainter {
  _ScoreChart(this.scores, this.warn, this.p);
  final List<double> scores;
  final List<bool> warn;
  final AppPalette p;
  static const maxScore = 3.0;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()..color = p.chartGrid..strokeWidth = 1;
    final y1 = size.height * (1 - 1 / maxScore);
    canvas.drawLine(Offset(0, y1), Offset(size.width, y1), grid..color = p.warning.withValues(alpha: 0.6));
    if (scores.length < 2) return;
    final dx = size.width / (scores.length - 1);
    final path = Path();
    for (var k = 0; k < scores.length; k++) {
      final y = size.height * (1 - (scores[k].clamp(0, maxScore) / maxScore));
      k == 0 ? path.moveTo(0, y) : path.lineTo(k * dx, y);
      if (warn[k]) {
        canvas.drawRect(Rect.fromLTWH(k * dx - dx / 2, 0, dx, size.height), Paint()..color = p.warning.withValues(alpha: 0.12));
      }
    }
    canvas.drawPath(path, Paint()..color = p.accent..style = PaintingStyle.stroke..strokeWidth = 1.6);
  }

  @override
  bool shouldRepaint(_ScoreChart old) => true;
}

class _ForecastCard extends StatelessWidget {
  const _ForecastCard({required this.forecast});
  final MonthlyForecast? forecast;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final text = Theme.of(context).textTheme;
    final f = forecast;
    return AppCard(
      key: const Key('forecast-card'),
      child: f == null
          ? Text('Forecast needs at least one elapsed day of the billing period.', style: text.bodySmall)
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final l in f.labels) DataBadge(l, key: Key('forecast-badge-$l'), color: p.accent),
                DataBadge('INPUT: ${f.inputSource}', color: f.inputSource == 'SIM' ? const Color(0xFFB98BFF) : p.neutral),
              ]),
              const SizedBox(height: Space.md),
              Text(context.trs('Predicted month-end household kWh'), style: text.bodySmall),
              Text('${f.predictedKwh.toStringAsFixed(0)} kWh', key: const Key('forecast-kwh'), style: text.headlineSmall),
              Text('Range ${f.lowKwh.toStringAsFixed(0)}–${f.highKwh.toStringAsFixed(0)} kWh · '
                  '${f.mtdKwh.toStringAsFixed(0)} kWh after ${f.daysElapsed} of ${f.daysInPeriod} days', style: text.bodySmall),
              if (f.predictedBracket != null) ...[
                const SizedBox(height: Space.sm),
                Text(
                  'Predicted tier: ${f.predictedBracket! + 1}'
                  '${f.crossesTier ? ' — crosses the ${f.boundaryKwh?.toStringAsFixed(0)} kWh boundary (now tier ${f.currentBracket! + 1})' : ' (no tier change)'}',
                  key: const Key('forecast-tier'),
                  style: text.bodyMedium!.copyWith(color: f.crossesTier ? p.warning : p.textPrimary),
                ),
              ],
              const SizedBox(height: Space.sm),
              Text('Model ${f.modelVersion}. Tier from your configured tariff. '
                  'Held-out test (UCI 2010): about as accurate as straight-line extrapolation (MAE ≈ 50 kWh on ~760 kWh months).',
                  style: text.bodySmall),
            ]),
    );
  }
}

class _CreditsCard extends StatelessWidget {
  const _CreditsCard();

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    Widget item(String title, String body) => Padding(
          padding: const EdgeInsets.only(bottom: Space.md),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: text.titleSmall),
            const SizedBox(height: 2),
            Text(body, style: text.bodySmall),
          ]),
        );
    return AppCard(
      key: const Key('edge-credits'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        item('UCI Individual Household Electric Power Consumption',
            'Hebrail, G. & Berard, A. (2006). UCI Machine Learning Repository, dataset 235. '
                'DOI 10.24432/C58K54. License CC BY 4.0. One household near Paris, 2006–2010. '
                'Used for house load profiles, normal house-side behaviour and the monthly forecast.'),
        item('Caltech ACN-Data (EV charging sessions)',
            'Lee, Z. J., Li, T., Low, S. H. (2019). ACN-Data: Analysis and Applications of an Open EV Charging Dataset. '
                'ACM e-Energy \'19. https://ev.caltech.edu/dataset. Not used in model v1: the API needs a registration '
                'token, so EV session shapes are SYNTHETIC until ACN data is downloaded.'),
        item('Synthetic data',
            'EV session shapes, sensor noise (SCT-013 / ZMPT101B) and all anomalies are generated. '
                'None of this data was measured with this project\'s sensors or at this house.'),
      ]),
    );
  }
}
