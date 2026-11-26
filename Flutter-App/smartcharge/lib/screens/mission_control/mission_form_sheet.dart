import 'package:flutter/material.dart';

import '../../core/di/app_scope.dart';
import '../../core/theme/tokens.dart';
import '../../state/mission_control.dart';
import '../../widgets/common/segmented_tabs.dart';

enum _Goal { departBy, window, estimate }

enum _Target { energy, battery }

/// Structured mission entry (works without the AI). The backend validates,
/// simulates and stores it; returns null on success, else an error message.
Future<String?> showMissionFormSheet(BuildContext context, MissionControlState mc) async {
  final spec = await showModalBottomSheet<Map<String, dynamic>>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => const _MissionForm(),
  );
  if (spec == null) return null;
  return mc.createMission(spec);
}

class _MissionForm extends StatefulWidget {
  const _MissionForm();

  @override
  State<_MissionForm> createState() => _MissionFormState();
}

class _MissionFormState extends State<_MissionForm> {
  _Goal _goal = _Goal.departBy;
  _Target _target = _Target.energy;
  TimeOfDay _departure = const TimeOfDay(hour: 7, minute: 0);
  TimeOfDay _winStart = const TimeOfDay(hour: 0, minute: 0);
  TimeOfDay _winEnd = const TimeOfDay(hour: 6, minute: 0);
  final _energy = TextEditingController();
  final _targetSoc = TextEditingController();
  final _currentSoc = TextEditingController();
  final _power = TextEditingController();
  String? _error;

  static String _hhmm(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  double? _num(TextEditingController c) => double.tryParse(c.text.replaceAll(',', '.'));

  Future<TimeOfDay?> _pick(TimeOfDay t) =>
      showTimePicker(context: context, initialTime: t, builder: (c, w) => MediaQuery(data: MediaQuery.of(c).copyWith(alwaysUse24HourFormat: true), child: w!));

  void _submit() {
    final spec = <String, dynamic>{
      'goal': switch (_goal) { _Goal.departBy => 'DEPART_BY', _Goal.window => 'WINDOW', _Goal.estimate => 'ESTIMATE' },
    };
    if (_target == _Target.energy) {
      final e = _num(_energy);
      if (e == null || e <= 0) return setState(() => _error = 'Enter the energy to add (kWh).');
      spec['targetEnergyKwh'] = e;
    } else {
      final t = _num(_targetSoc);
      final c = _num(_currentSoc);
      if (t == null || c == null) return setState(() => _error = 'Enter the current and target battery %.');
      spec['targetSocPct'] = t;
      spec['currentSocPct'] = c;
    }
    if (_goal == _Goal.departBy) spec['departureLocal'] = _hhmm(_departure);
    if (_goal == _Goal.window) {
      spec['windowStartLocal'] = _hhmm(_winStart);
      spec['windowEndLocal'] = _hhmm(_winEnd);
    }
    final pw = _num(_power);
    if (pw != null) spec['assumedPowerW'] = pw * 1000;
    Navigator.pop(context, spec);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final settings = context.settings;
    return Padding(
      padding: EdgeInsets.fromLTRB(Space.gutter, 0, Space.gutter, MediaQuery.viewInsetsOf(context).bottom + Space.xxl),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('New charging mission', style: t.titleMedium),
            const SizedBox(height: Space.md),
            SegmentedTabs<_Goal>(
              values: _Goal.values,
              selected: _goal,
              label: (g) => switch (g) { _Goal.departBy => 'Depart by', _Goal.window => 'Window', _Goal.estimate => 'Estimate' },
              onChanged: (g) => setState(() => _goal = g),
            ),
            const SizedBox(height: Space.md),
            if (_goal == _Goal.departBy)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Departure time'),
                trailing: Text(_hhmm(_departure), style: t.titleMedium),
                onTap: () async {
                  final v = await _pick(_departure);
                  if (v != null) setState(() => _departure = v);
                },
              ),
            if (_goal == _Goal.window)
              Row(children: [
                Expanded(
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('From'),
                    trailing: Text(_hhmm(_winStart), style: t.titleMedium),
                    onTap: () async {
                      final v = await _pick(_winStart);
                      if (v != null) setState(() => _winStart = v);
                    },
                  ),
                ),
                const SizedBox(width: Space.lg),
                Expanded(
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('To'),
                    trailing: Text(_hhmm(_winEnd), style: t.titleMedium),
                    onTap: () async {
                      final v = await _pick(_winEnd);
                      if (v != null) setState(() => _winEnd = v);
                    },
                  ),
                ),
              ]),
            SegmentedTabs<_Target>(
              values: _Target.values,
              selected: _target,
              label: (x) => x == _Target.energy ? 'Energy (kWh)' : 'Battery %',
              onChanged: (x) => setState(() => _target = x),
            ),
            if (_target == _Target.energy)
              TextField(
                controller: _energy,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Energy to add', suffixText: 'kWh'),
              )
            else ...[
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: _currentSoc,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Battery now (from the car)', suffixText: '%'),
                  ),
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: TextField(
                    controller: _targetSoc,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Target', suffixText: '%'),
                  ),
                ),
              ]),
              if (settings.vehicleCapacityKwh == null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Set the battery capacity in Settings → Vehicle, or the mission stays a draft.', style: t.bodySmall),
                ),
            ],
            TextField(
              controller: _power,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Vehicle charging power (optional)',
                suffixText: 'kW',
                helperText: 'Leave empty to use the measured power or recorded history.',
              ),
            ),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: Space.sm), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
            const SizedBox(height: Space.lg),
            FilledButton(onPressed: _submit, child: const Text('Validate & simulate')),
            const SizedBox(height: Space.xs),
            Text('The backend checks the inputs, runs the Digital Twin and waits for your approval. It never starts charging.', style: t.bodySmall),
          ],
        ),
      ),
    );
  }
}
