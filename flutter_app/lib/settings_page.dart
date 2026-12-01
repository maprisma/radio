import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/settings.dart';

import 'radio_model.dart';

/// Maprisma-standard settings page for Maprisma Radio.
class RadioSettingsPage extends StatelessWidget {
  const RadioSettingsPage({
    super.key,
    required this.settings,
    required this.model,
    required this.onSetting,
    required this.onBack,
    this.onSyncEarthRadioMap,
  });

  final Map<String, dynamic> settings;
  final RadioModel model;
  final void Function(String key, Object? value) onSetting;
  final VoidCallback onBack;
  final VoidCallback? onSyncEarthRadioMap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final lang = settings['language'] as String? ?? 'auto';
    final appearance = settings['appearance'] as String? ?? 'desktop';
    final corners = settings['corners'] as String? ?? 'desktop';
    final mapSkin = settings['map_skin'] as String? ?? 'auto';
    final showBorders = settings['show_borders'] != false;
    final autoRotate = settings['auto_rotate'] != false;
    final dayNight = settings['day_night'] != false;
    final f12 = settings['screenshot_key'] != false;

    final sourceText = switch (model.catalogSource) {
      CatalogSource.live => tr('Live directory'),
      CatalogSource.cache => tr('Cached directory'),
      CatalogSource.seed => tr('Built-in starter list'),
    };

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 16, 4),
          child: Row(
            children: [
              TextButton.icon(
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: Text(tr('Back to globe')),
              ),
            ],
          ),
        ),
        Expanded(
          child: SettingsPage(
            title: tr('Settings'),
            children: [
              SettingsSection(
                title: tr('Window'),
                children: [
                  SettingsChoice<String>(
                    title: tr('Language'),
                    description: tr('Interface language for Maprisma Radio'),
                    value: lang,
                    choices: [
                      ('auto', tr('System default')),
                      for (final e in languageNames.entries) (e.key, e.value),
                    ],
                    onChanged: (v) => onSetting('language', v),
                  ),
                  SettingsChoice<String>(
                    title: tr('Appearance'),
                    description: tr(
                      'Follow the desktop theme or switch light and dark',
                    ),
                    value: appearance,
                    choices: [
                      ('desktop', tr('Follow the desktop')),
                      ('light', tr('Light')),
                      ('dark', tr('Dark')),
                    ],
                    onChanged: (v) => onSetting('appearance', v),
                  ),
                  SettingsChoice<String>(
                    title: tr('Corners'),
                    value: corners,
                    choices: [
                      ('desktop', tr('Follow the desktop')),
                      ('rounded', tr('Rounded')),
                      ('slight', tr('Slightly rounded')),
                      ('square', tr('Square')),
                    ],
                    onChanged: (v) => onSetting('corners', v),
                  ),
                  SettingsToggle(
                    title: tr('F12 takes a screenshot'),
                    description: tr(
                      'Saves the window into Pictures/Maprisma Radio',
                    ),
                    value: f12,
                    onChanged: (v) => onSetting('screenshot_key', v),
                  ),
                ],
              ),
              SettingsSection(
                title: tr('Map, Globe & Radio Directory'),
                children: [
                  SettingsChoice<String>(
                    title: tr('Map skin'),
                    description: tr('Default OpenStreetMap & Atlas skin'),
                    value: mapSkin,
                    choices: [
                      ('auto', tr('Automatic (follows theme)')),
                      for (final s in radioMapSkins) (s.id, tr(s.labelKey)),
                    ],
                    onChanged: (v) => onSetting('map_skin', v),
                  ),
                  SettingsToggle(
                    title: tr('Country borders overlay'),
                    description: tr(
                      'Draw crisp Natural Earth country borders over every map skin',
                    ),
                    value: showBorders,
                    onChanged: (v) => onSetting('show_borders', v),
                  ),
                  SettingsToggle(
                    title: tr('Gently rotate globe when idle'),
                    description: tr(
                      'Pauses automatically while dragging or playing',
                    ),
                    value: autoRotate,
                    onChanged: (v) => onSetting('auto_rotate', v),
                  ),
                  SettingsToggle(
                    title: tr('Live Day/Night terminator'),
                    description: tr(
                      'Shade the 3D Earth Atlas using the real-time UTC sun position',
                    ),
                    value: dayNight,
                    onChanged: (v) => onSetting('day_night', v),
                  ),
                  SettingsRow(
                    title: tr('Station directory'),
                    description: trf('{0} stations loaded · {1}', [
                      model.allStations.length,
                      sourceText,
                    ]),
                    trailing: OutlinedButton.icon(
                      onPressed: model.loadingCatalog
                          ? null
                          : model.refreshCatalog,
                      icon: model.loadingCatalog
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh_rounded, size: 17),
                      label: Text(tr('Refresh now')),
                    ),
                  ),
                  if (onSyncEarthRadioMap != null)
                    SettingsRow(
                      title: tr('Shared Favorites'),
                      description: tr(
                        'Import saved favorites from Earth Radio Map without duplicating existing entries',
                      ),
                      trailing: OutlinedButton.icon(
                        onPressed: onSyncEarthRadioMap,
                        icon: const Icon(Icons.sync_rounded, size: 17),
                        label: Text(tr('Import from Earth Radio Map')),
                      ),
                    ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  tr(
                    'Station metadata by radio-browser.info · Map tiles by OpenStreetMap, Esri & OpenTopoMap, no API key needed · Borders by Natural Earth (Public Domain)',
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
