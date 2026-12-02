import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/settings.dart';

import 'guide_updates.dart';

/// Settings › "Programme guides & stations": one row per continent (SPEC §10.3).
class GuideUpdatesSection extends StatelessWidget {
  const GuideUpdatesSection({super.key, required this.guides});

  final GuideUpdates guides;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([guides, guides.model]),
    builder: (context, _) {
      final g = guides;
      final scheme = Theme.of(context).colorScheme;
      final small = Theme.of(context).textTheme.bodySmall;
      return SettingsSection(
        title: tr('Programme guides & stations'),
        note: tr(
          'Lists are signed by the developer; only programme guide addresses and station data are downloaded — never code.',
        ),
        children: [
          SettingsRow(
            key: const ValueKey('guides-header'),
            title: tr('Updates'),
            description:
                g.checkError ??
                (g.index == null
                    ? tr('Nothing is downloaded until you click.')
                    : trf('Signed list from {0} checked.', [g.index!.generated])),
            trailing: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('guides-check'),
                  onPressed: g.checking || g.updatingAll ? null : () => unawaited(g.checkForUpdates()),
                  icon: g.checking
                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.verified_outlined, size: 17),
                  label: Text(tr('Check for updates')),
                ),
                if (g.updatingAll)
                  OutlinedButton.icon(
                    key: const ValueKey('guides-cancel-all'),
                    onPressed: g.cancelAll,
                    icon: const Icon(Icons.close_rounded, size: 17),
                    label: Text(tr('Cancel')),
                  )
                else
                  FilledButton.tonalIcon(
                    key: const ValueKey('guides-update-all'),
                    onPressed: g.busy ? null : () => unawaited(g.updateAll()),
                    icon: const Icon(Icons.download_rounded, size: 17),
                    label: Text(tr('Update all')),
                  ),
              ],
            ),
          ),
          for (final id in guideContinents) _row(context, g, id, scheme, small),
        ],
      );
    },
  );

  Widget _row(BuildContext context, GuideUpdates g, String id, ColorScheme scheme, TextStyle? small) {
    final status = g.row(id);
    final enabled = g.state.of(id).enabled;
    final at = g.updatedAt(id);
    final String when;
    if (g.updateAvailable(id)) {
      when = tr('Update available');
    } else if (at > 0) {
      final day = localWall(at, g.model.programmes.zone);
      when = trf('Updated {0}', [MaterialLocalizations.of(context).formatShortDate(day)]);
    } else {
      when = tr('Never updated');
    }
    final lines = [
      trf('{0} stations in your list · programme guides for {1} stations', [g.stationCount(id), enabled ? g.guideCount(id) : 0]),
      if (status.busy) status.progress else when,
    ];
    return Column(
      key: ValueKey('guides-row-$id'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SettingsRow(
          title: tr(viewTabFromId(id).labelKey),
          description: lines.join('\n'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Tooltip(
                message: tr('Programme guides for this continent'),
                child: Switch(
                  key: ValueKey('guides-switch-$id'),
                  value: enabled,
                  onChanged: status.busy ? null : (v) => g.setEnabled(id, v),
                ),
              ),
              const SizedBox(width: 8),
              if (status.busy) ...[
                const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 8),
                TextButton(
                  key: ValueKey('guides-cancel-$id'),
                  onPressed: () => g.cancel(id),
                  child: Text(tr('Cancel')),
                ),
              ] else
                OutlinedButton(
                  key: ValueKey('guides-update-$id'),
                  onPressed: g.busy ? null : () => unawaited(g.update(id)),
                  child: Text(tr('Update')),
                ),
            ],
          ),
        ),
        if (status.error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Text(
              status.error!,
              key: ValueKey('guides-error-$id'),
              style: small?.copyWith(color: scheme.error),
            ),
          ),
      ],
    );
  }
}
