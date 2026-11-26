import 'package:flutter/material.dart';

import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/formatters.dart';
import '../../egypt/cliff.dart';
import '../../l10n/l10n.dart';
import '../../state/local_missions.dart';
import '../../twin/twin_run.dart';
import '../../widgets/ai/ai_widgets.dart';
import '../../widgets/common/data_badge.dart';
import '../../widgets/common/surfaces.dart';

const _local = Color(0xFF34C3A0);

/// Missions that work without the backend (Demo Mode): created from a plan,
/// re-simulated on the phone ("validated locally"), approved by the user,
/// run on the VIRTUAL wallbox, completed with a summary.
class LocalMissionsSection extends StatelessWidget {
  const LocalMissionsSection({super.key});

  static RunPlan defaultPlan(BuildContext context) =>
      context.twinRun.draft ??
      RunPlan(
        capacityKwh: context.settings.vehicleCapacityKwh ?? 40,
        startSocPct: 30,
        targetSocPct: 80,
        monthToDateKwh: context.cost.snapshot.totalKwh,
        tariff: context.settings.tariff,
        label: 'Overnight to 80 %',
      );

  /// Local re-simulation of a plan (same formulas as the Twin).
  static LocalMission createFrom(BuildContext context, RunPlan p) {
    final wallKwh = p.capacityKwh * (p.targetSocPct - p.startSocPct) / 100 / 0.9;
    final hours = wallKwh / (p.chargerSettingA * 0.23);
    final cost = CliffAnalysis.of(p.tariff, monthToDateKwh: p.monthToDateKwh, sessionKwh: wallKwh).sessionCostEgp;
    return context.localMissions.create(p,
        title: '${p.label} · ${p.startSocPct.round()} → ${p.targetSocPct.round()} %',
        predictedCompletion: DateTime.now().add(Duration(minutes: (hours * 60).round())),
        predictedCostEgp: cost);
  }

  @override
  Widget build(BuildContext context) {
    final store = context.localMissions;
    final ar = context.lang == AppLanguage.ar;
    return ListenableBuilder(
      listenable: Listenable.merge([store, context.twinRun]),
      builder: (context, _) {
        final t = Theme.of(context).textTheme;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SectionHeader(
            ar ? 'مهام بدون إنترنت' : 'Offline missions',
            trailing: TextButton.icon(
              key: const Key('local-mission-new'),
              onPressed: () => createFrom(context, defaultPlan(context)),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: Text(ar ? 'جديدة' : 'New'),
            ),
          ),
          Text(
            ar
                ? 'تُحاكى على الهاتف (تحقق محلي)، وتنتظر موافقتك، ثم تعمل على الجهاز الافتراضي فقط.'
                : 'Re-simulated on this phone (validated locally), wait for your approval, then run on the virtual wallbox only.',
            style: t.bodySmall?.copyWith(fontSize: 11),
          ),
          const SizedBox(height: Space.sm),
          for (final m in store.missions.take(4)) _LocalMissionCard(mission: m, ar: ar),
        ]);
      },
    );
  }
}

class _LocalMissionCard extends StatelessWidget {
  const _LocalMissionCard({required this.mission, required this.ar});
  final LocalMission mission;
  final bool ar;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final m = mission;
    final run = context.twinRun;
    final (label, color) = switch (m.status) {
      LocalMissionStatus.awaitingApproval => (ar ? 'بانتظار الموافقة' : 'AWAITING APPROVAL', p.warning),
      LocalMissionStatus.active => (ar ? 'تعمل (محاكاة)' : 'ACTIVE (SIM)', p.accent),
      LocalMissionStatus.completed => (ar ? 'اكتملت' : 'COMPLETED', p.positive),
      LocalMissionStatus.failed => (ar ? 'توقفت' : 'STOPPED', p.critical),
      LocalMissionStatus.cancelled => (ar ? 'أُلغيت' : 'CANCELLED', p.neutral),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.sm),
      child: AppCard(
        key: Key('local-mission-${m.id}'),
        padding: const EdgeInsets.all(Space.md),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(m.title, style: t.titleSmall),
            DataBadge(label, color: color),
            DataBadge(ar ? 'تحقق محلي' : LocalMission.validation.toUpperCase(), color: _local),
          ]),
          const SizedBox(height: 4),
          Text(
            '${ar ? 'متوقع' : 'Predicted'}: ${m.predictedCompletion == null ? '—' : Fmt.time(m.predictedCompletion!)}'
            ' · ≈ ${m.predictedCostEgp?.toStringAsFixed(1) ?? '—'} EGP · ${m.plan.chargerSettingA.round()} A',
            style: AppType.mono(p).copyWith(fontSize: 11.5),
          ),
          if (m.status == LocalMissionStatus.active && run.plan != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: LinearProgressIndicator(value: run.progress, minHeight: 5, borderRadius: BorderRadius.circular(3)),
            ),
          if (m.summary != null) ...[
            const SizedBox(height: 6),
            AiSourceBadge(source: m.summarySource),
            const SizedBox(height: 2),
            Text(m.summary!, style: t.bodySmall),
          ],
          if (m.isOpen)
            Padding(
              padding: const EdgeInsets.only(top: Space.sm),
              child: Row(children: [
                if (m.status == LocalMissionStatus.awaitingApproval)
                  FilledButton(
                    key: Key('local-mission-approve-${m.id}'),
                    onPressed: run.available ? () => context.localMissions.approve(m.id) : null,
                    child: Text(run.available ? (ar ? 'موافقة وتشغيل (محاكاة)' : 'Approve & run (SIM)') : (ar ? 'يتطلب وضع المحاكاة' : 'Needs Simulation mode')),
                  ),
                const SizedBox(width: Space.sm),
                TextButton(onPressed: () => context.localMissions.cancel(m.id), child: Text(ar ? 'إلغاء' : 'Cancel')),
              ]),
            ),
        ]),
      ),
    );
  }
}
