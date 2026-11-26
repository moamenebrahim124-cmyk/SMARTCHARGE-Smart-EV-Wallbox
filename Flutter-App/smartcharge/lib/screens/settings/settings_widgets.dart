import 'package:flutter/material.dart';

import '../../core/theme/app_palette.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/tokens.dart';
import '../../widgets/common/surfaces.dart';

class SettingsGroup extends StatelessWidget {
  const SettingsGroup({super.key, required this.title, required this.children, this.footer});

  final String title;
  final List<Widget> children;
  final String? footer;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(title),
        AppCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) Divider(height: 1, indent: 56, color: p.border),
                children[i],
              ],
            ],
          ),
        ),
        if (footer != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, Space.sm, 4, 0),
            child: Text(footer!, style: Theme.of(context).textTheme.bodySmall),
          ),
      ],
    );
  }
}

class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.value,
    this.trailing,
    this.onTap,
    this.comingSoon = false,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String? value;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool comingSoon;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final enabled = !comingSoon;
    return Semantics(
      enabled: enabled,
      label: comingSoon ? '$title, coming soon' : null,
      child: InkWell(
        onTap: enabled ? onTap : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md),
            child: Row(
              children: [
                Icon(icon, size: 22, color: enabled ? p.textSecondary : p.textTertiary),
                const SizedBox(width: Space.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: Theme.of(context).textTheme.titleSmall!.copyWith(color: enabled ? p.textPrimary : p.textTertiary)),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(subtitle!, style: Theme.of(context).textTheme.bodySmall),
                      ],
                    ],
                  ),
                ),
                if (comingSoon)
                  const ComingSoonBadge()
                else ...[
                  if (value != null)
                    Flexible(
                      child: Padding(
                        padding: const EdgeInsets.only(left: Space.sm),
                        child: Text(value!, style: AppType.mono(p).copyWith(fontSize: 12.5), overflow: TextOverflow.ellipsis, textAlign: TextAlign.right),
                      ),
                    ),
                  ?trailing,
                  if (trailing == null && onTap != null) ...[
                    const SizedBox(width: Space.xs),
                    Icon(Icons.chevron_right_rounded, color: p.textTertiary, size: 20),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class ComingSoonBadge extends StatelessWidget {
  const ComingSoonBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(borderRadius: Radii.chip, border: Border.all(color: p.borderStrong)),
      child: Text('COMING SOON', style: AppType.overline(p).copyWith(fontSize: 9, letterSpacing: 1)),
    );
  }
}
