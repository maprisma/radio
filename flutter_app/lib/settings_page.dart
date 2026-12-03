import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/settings.dart';

import 'guide_updates_section.dart';
import 'radio_model.dart';

/// Maprisma-standard settings page for Maprisma Radio.
class RadioSettingsPage extends StatefulWidget {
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
  State<RadioSettingsPage> createState() => _RadioSettingsPageState();
}

class _RadioSettingsPageState extends State<RadioSettingsPage> {
  String? _pendingFavConfirmKey;

  Map<String, dynamic> get settings => widget.settings;
  RadioModel get model => widget.model;
  void Function(String key, Object? value) get onSetting => widget.onSetting;
  VoidCallback get onBack => widget.onBack;
  VoidCallback? get onSyncEarthRadioMap => widget.onSyncEarthRadioMap;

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
    final startSmallView = settings['start_small_view'] == true;
    final hideMap = settings['hide_map'] == true;

    final rawAiEnabled = settings['ai_enabled'];
    final aiMode = rawAiEnabled == true
        ? 'on'
        : (rawAiEnabled == false ? 'off' : 'auto');
    final aiHelperValue = normalizeAiHelperSetting(settings['ai_helper']);
    final aiTokenHint = settings['ai_token_hint'] != false;
    final aiTypedOnly = settings['ai_typed_only'] == true;
    final activeHelper = model.activeAiHelper(settings);
    final aiShareFavorites = aiShareFavoritesMatchesHelper(
      settings,
      activeHelper,
    );
    final activeConsentKey = activeHelper != null
        ? aiHelperConsentKey(activeHelper)
        : null;
    final showFavConfirm =
        !aiTypedOnly &&
        !aiShareFavorites &&
        activeHelper != null &&
        _pendingFavConfirmKey != null &&
        _pendingFavConfirmKey == activeConsentKey;
    final readyHelpers = model.readyAiHelpers;
    final autoResolved = resolveRadioAiHelper(
      sharedHelper: model.sharedAiHelper,
      helpers: readyHelpers,
    );
    final aiHelperChoices = <(String, String)>[
      (
        '',
        autoResolved != null
            ? trf('Automatic ({0})', [
                autoResolved.local
                    ? trf('{0} · Local', [autoResolved.name])
                    : autoResolved.name,
              ])
            : tr('Automatic'),
      ),
      for (final h in readyHelpers)
        (h.id, h.local ? trf('{0} · Local', [h.name]) : h.name),
    ];
    if (aiHelperValue.isNotEmpty &&
        !aiHelperChoices.any((c) => c.$1 == aiHelperValue)) {
      aiHelperChoices.add((aiHelperValue, aiHelperValue));
    }
    final readyNames = [
      for (final h in readyHelpers)
        h.local ? trf('{0} · Local', [h.name]) : h.name,
    ];
    final aiStatusDescription = model.aiHelpersLoading
        ? tr('Checking AI helpers…')
        : (readyNames.isEmpty
              ? tr(
                  'No AI agent or local LLM ready. Sign in to an AI CLI agent or start Ollama, llama-server, or LM Studio.',
                )
              : trf('Ready: {0}', [readyNames.join(', ')]));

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
                  SettingsToggle(
                    key: const ValueKey('settings-start-small-view'),
                    title: tr('Start in small view'),
                    description: tr(
                      'Open as a compact mini-player without the map, view tabs, or genre bar',
                    ),
                    value: startSmallView,
                    onChanged: (v) => onSetting('start_small_view', v),
                  ),
                  SettingsToggle(
                    key: const ValueKey('settings-hide-map'),
                    title: tr('Hide map column'),
                    description: tr(
                      'Hide the center map and 3D globe column and show Favorites and Stations side by side',
                    ),
                    value: hideMap,
                    onChanged: (v) => onSetting('hide_map', v),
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
              GuideUpdatesSection(guides: model.guides),
              SettingsSection(
                title: tr('AI'),
                children: [
                  SettingsChoice<String>(
                    key: const ValueKey('settings-ai-enabled'),
                    title: tr('Ask AI'),
                    description: tr(
                      'Topics scout, station finder, now playing context, and listening briefings via an AI agent or local LLM',
                    ),
                    value: aiMode,
                    choices: [
                      ('auto', tr('Automatic')),
                      ('on', tr('Always on')),
                      ('off', tr('Off')),
                    ],
                    onChanged: (v) => onSetting(
                      'ai_enabled',
                      v == 'on' ? true : (v == 'off' ? false : null),
                    ),
                  ),
                  SettingsChoice<String>(
                    key: const ValueKey('settings-ai-helper'),
                    title: tr('AI helper'),
                    description: tr(
                      'Choose an AI agent or local LLM (Ollama, llama-server, LM Studio, or pi local models)',
                    ),
                    value: aiHelperValue,
                    choices: aiHelperChoices,
                    onChanged: (v) => onSetting('ai_helper', v),
                  ),
                  SettingsRow(
                    key: const ValueKey('settings-ai-status'),
                    title: tr('Available AI helpers'),
                    description: aiStatusDescription,
                    trailing: OutlinedButton.icon(
                      key: const ValueKey('settings-ai-refresh'),
                      onPressed: model.aiHelpersLoading
                          ? null
                          : () => unawaited(model.refreshAiHelpers()),
                      icon: model.aiHelpersLoading
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh_rounded, size: 17),
                      label: Text(tr('Refresh')),
                    ),
                  ),
                  SettingsToggle(
                    key: const ValueKey('settings-ai-token-hint'),
                    title: tr('Show token usage hint'),
                    description: tr(
                      'Display a closable note on the Ask AI screen when using a cloud AI agent',
                    ),
                    value: aiTokenHint,
                    onChanged: (v) => onSetting('ai_token_hint', v),
                  ),
                  SettingsToggle(
                    key: const ValueKey('settings-ai-typed-only'),
                    title: tr('Only send what I typed'),
                    description: tr(
                      'Limit Ask AI requests to the text you type — no playing station, recent songs, or station list',
                    ),
                    value: aiTypedOnly,
                    onChanged: (v) {
                      if (v) setState(() => _pendingFavConfirmKey = null);
                      onSetting('ai_typed_only', v);
                    },
                  ),
                  SettingsToggle(
                    key: const ValueKey('settings-ai-share-favorites'),
                    title: tr('Include saved favorites in Ask AI'),
                    description: tr(
                      'Send saved favorite station names (including custom nicknames) with Programme & schedule AI prompts',
                    ),
                    value: aiShareFavorites,
                    onChanged: (aiTypedOnly || activeHelper == null)
                        ? null
                        : (v) {
                            if (v) {
                              setState(
                                () => _pendingFavConfirmKey = activeConsentKey,
                              );
                            } else {
                              setState(() => _pendingFavConfirmKey = null);
                              onSetting('ai_share_favorites', false);
                            }
                          },
                  ),
                  if (showFavConfirm)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                      child: Container(
                        key: const ValueKey('settings-ai-fav-confirm'),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: scheme.primary.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: scheme.primary.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              trf('Send saved favorites to {0}?', [
                                activeHelper.name,
                              ]),
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              activeHelper.local
                                  ? trf(
                                      'This includes your saved favorite station names (including custom nicknames) in Programme & schedule prompts sent to {0} (local LLM). Without this, saved favorites are not sent and are still matched locally.',
                                      [activeHelper.name],
                                    )
                                  : trf(
                                      'This sends your saved favorite station names (including custom nicknames) to {0} (cloud helper) with Programme & schedule requests. Without this, saved favorites are never sent and are still matched locally.',
                                      [activeHelper.name],
                                    ),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                OutlinedButton(
                                  key: const ValueKey('settings-ai-fav-cancel'),
                                  onPressed: () => setState(
                                    () => _pendingFavConfirmKey = null,
                                  ),
                                  child: Text(tr('Cancel')),
                                ),
                                FilledButton(
                                  key: const ValueKey('settings-ai-fav-accept'),
                                  onPressed: () {
                                    setState(
                                      () => _pendingFavConfirmKey = null,
                                    );
                                    onSetting('ai_share_favorites', true);
                                  },
                                  child: Text(tr('Include favorites')),
                                ),
                              ],
                            ),
                          ],
                        ),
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
