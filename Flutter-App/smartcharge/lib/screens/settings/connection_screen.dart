import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';

import '../../screens/simulator/simulation_banner.dart';
import 'package:flutter/services.dart';

import '../../core/di/app_scope.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../models/models.dart';
import '../../services/cloud/cloud.dart';
import '../../state/app_settings.dart';
import '../../widgets/common/segmented_tabs.dart';
import '../../widgets/common/surfaces.dart';
import '../../widgets/status_chip/status_chip.dart';
import '../../widgets/common/status_presentation.dart';

/// Choose between the simulator and the physical ESP32 on local Wi-Fi.
class ConnectionScreen extends StatefulWidget {
  const ConnectionScreen({super.key});

  @override
  State<ConnectionScreen> createState() => _ConnectionScreenState();
}

class _ConnectionScreenState extends State<ConnectionScreen> {
  late final AppSettings _s = context.settings;
  late ConnectionMode _mode = _s.connectionMode;
  late Esp32TransportKind _transport = _s.transport;
  late final _host = TextEditingController(text: _s.esp32Host);
  late final _port = TextEditingController(text: '${_s.esp32Port}');
  late final _cloudUrl = TextEditingController(text: _s.cloudUrl);
  final _pairCode = TextEditingController();
  String? _pairMessage;
  bool _pairing = false;
  bool _applying = false;

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _cloudUrl.dispose();
    _pairCode.dispose();
    super.dispose();
  }

  bool get _valid {
    if (_mode == ConnectionMode.simulator) return true;
    if (_mode == ConnectionMode.remote) {
      return isAllowedCloudUri(Uri.tryParse(_cloudUrl.text.trim())) && _s.cloudToken != null;
    }
    final port = int.tryParse(_port.text);
    return _host.text.trim().isNotEmpty && port != null && port > 0 && port < 65536;
  }

  Future<void> _apply() async {
    setState(() => _applying = true);
    _s
      ..connectionMode = _mode
      ..transport = _transport
      ..esp32Host = _host.text
      ..esp32Port = int.tryParse(_port.text) ?? 80
      ..cloudUrl = _cloudUrl.text;
    await context.services.connect();
    if (mounted) setState(() => _applying = false);
  }

  Future<void> _pair() async {
    setState(() {
      _pairing = true;
      _pairMessage = null;
    });
    try {
      final url = Uri.parse(_cloudUrl.text.trim());
      if (!isAllowedCloudUri(url)) {
        throw StateError('Use https://… (internet backend) or http://<laptop IP>:8787 (demo backend on the same Wi-Fi).');
      }
      final r = await RemoteWallboxService.pair(createCloudHttp(), url, _pairCode.text);
      _s
        ..cloudUrl = _cloudUrl.text
        ..setCloudPairing(r.token, '${r.name} (${r.deviceId})');
      _pairCode.clear();
      _pairMessage = 'Paired with ${r.name} (${r.deviceId}). Tap CONNECT.';
    } on StateError catch (e) {
      _pairMessage = e.message;
    } catch (_) {
      _pairMessage = 'No connection to the backend. Check the address, that the phone is on the same Wi-Fi as the laptop, and that start_demo.bat is running.';
    }
    if (mounted) setState(() => _pairing = false);
  }

  List<Widget> _remoteSection(BuildContext context) {
    final paired = _s.cloudToken != null;
    return [
      const SectionHeader('Cloud relay'),
      TextField(
        controller: _cloudUrl,
        keyboardType: TextInputType.url,
        decoration: InputDecoration(labelText: context.trs('Backend address (https://… or http://<laptop IP>:8787)')),
        onChanged: (_) => setState(() {}),
      ),
      const SectionHeader('Pairing'),
      Text(
        paired
            ? 'Paired with ${_s.cloudDeviceName ?? 'a wallbox'}.'
            : 'Not paired. On the wallbox run "cloud pair" (or use the pairing button) and enter the 8-digit code shown on its display.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      const SizedBox(height: Space.sm),
      Row(
        children: [
          Expanded(
            child: TextField(
              key: const Key('pairCode'),
              controller: _pairCode,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9-]'))],
              decoration: InputDecoration(labelText: context.trs('Pairing code (8 digits)')),
            ),
          ),
          const SizedBox(width: Space.md),
          OutlinedButton(onPressed: _pairing ? null : _pair, child: Text(_pairing ? '…' : 'PAIR')),
        ],
      ),
      if (_pairMessage != null) ...[const SizedBox(height: Space.sm), Text(_pairMessage!, style: Theme.of(context).textTheme.titleSmall)],
      if (paired) TextButton(onPressed: () => setState(_s.clearCloudPairing), child: Text(context.trs('FORGET PAIRING'))),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final c = context.wallbox;
    return Scaffold(
      appBar: AppBar(title: Text(context.trs('Connection'))),
      body: SimulationBannerBody(show: context.settings.connectionMode == ConnectionMode.simulator, child: ListView(
        padding: const EdgeInsets.fromLTRB(Space.gutter, Space.sm, Space.gutter, Space.xxxl),
        children: [
          ListenableBuilder(
            listenable: c,
            builder: (context, _) {
              final (label, tone) = switch (c.link.phase) {
                LinkPhase.connected => ('Connected · ${c.link.transport}', Tone.positive),
                LinkPhase.connecting => ('Connecting…', Tone.accent),
                LinkPhase.stale => ('No data (timeout)', Tone.warning),
                LinkPhase.unreachable => ('Unreachable · retrying', Tone.warning),
                LinkPhase.disconnected => ('Disconnected', Tone.neutral),
              };
              return Align(
                alignment: Alignment.centerLeft,
                child: StatusChip(label: label, tone: tone),
              );
            },
          ),
          SectionHeader(context.trs('Source')),
          SegmentedTabs<ConnectionMode>(
            values: ConnectionMode.values,
            selected: _mode,
            label: (m) => switch (m) {
              ConnectionMode.simulator => context.trs('Simulator'),
              ConnectionMode.esp32 => context.trs('Local Wi-Fi'),
              ConnectionMode.remote => context.trs('Internet'),
            },
            onChanged: (m) => setState(() => _mode = m),
          ),
          const SizedBox(height: Space.sm),
          Text(switch (_mode) {
            ConnectionMode.simulator => context.trs('Physics-based simulation of the wallbox for development and demos. No hardware needed.'),
            ConnectionMode.esp32 =>
              'Connect to the wallbox on your local network. By default the ESP32 runs its own access point at 192.168.4.1.',
            ConnectionMode.remote =>
              'Reach the wallbox from anywhere (mobile data or any Wi-Fi) through the SmartCharge cloud relay. '
                  'Pair once with the code shown on the wallbox display.',
          }, style: Theme.of(context).textTheme.bodySmall),
          if (_mode == ConnectionMode.remote) ..._remoteSection(context),
          if (_mode == ConnectionMode.esp32) ...[
            const SectionHeader('Wallbox address'),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: _host,
                    keyboardType: TextInputType.url,
                    decoration: InputDecoration(labelText: context.trs('Host / IP')),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: TextField(
                    controller: _port,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: InputDecoration(labelText: context.trs('Port')),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ],
            ),
            const SectionHeader('Protocol'),
            SegmentedTabs<Esp32TransportKind>(
              values: Esp32TransportKind.values,
              selected: _transport,
              label: (t) => t == Esp32TransportKind.webSocket ? 'WebSocket' : 'HTTP polling',
              onChanged: (t) => setState(() => _transport = t),
            ),
            const SizedBox(height: Space.sm),
            Text(
              _transport == Esp32TransportKind.webSocket
                  ? 'Recommended. Live push updates (ws://host:port/ws), lowest latency.'
                  : 'Fallback for firmware without WebSocket: polls /api/v1/telemetry every second.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          const SizedBox(height: Space.xxl),
          FilledButton(
            onPressed: _valid && !_applying ? _apply : null,
            child: _applying
                ? SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2, color: p.onAccent))
                : Text(context.trs('CONNECT')),
          ),
          const SizedBox(height: Space.lg),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_mode == ConnectionMode.remote ? 'REMOTE · CLOUD RELAY' : context.trs('LOCAL'), style: AppType.overline(p)),
                const SizedBox(height: Space.sm),
                Text(
                  _mode == ConnectionMode.remote
                      ? 'Commands go through the authenticated cloud relay; the wallbox validates every command itself. '
                            'A remote START still needs the card authorization from the wallbox reader, and the wallbox keeps '
                            'controlling charging even if the internet connection drops.'
                      : 'The app talks directly to the ESP32 on your network. No cloud service is involved, and the wallbox '
                            'keeps controlling charging even if the app disconnects.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      )),
    );
  }
}
