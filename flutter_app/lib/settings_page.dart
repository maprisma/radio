import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/settings.dart';
import 'package:maprisma_ui/skin.dart';
import 'package:maprisma_ui/update.dart';

import 'ai_destination.dart';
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
    this.updater,
    this.initialCategory,
  });

  final Map<String, dynamic> settings;
  final RadioModel model;
  final void Function(String key, Object? value) onSetting;
  final VoidCallback onBack;
  final VoidCallback? onSyncEarthRadioMap;
  final Updater? updater;
  final String? initialCategory;

  @override
  State<RadioSettingsPage> createState() => _RadioSettingsPageState();
}

class _RadioSettingsPageState extends State<RadioSettingsPage> {
  String? _pendingFavConfirmKey;
  late ToolInstallStatus _ytDlpStatus;
  late WhisperSetupStatus _whisperStatus;
  bool _probingYtDlp = false;
  String? _downloadingModelId;
  double _downloadProgress = 0.0;
  bool _cancelModelDownload = false;
  String? _downloadError;
  String _selectedCategory = 'window';

  final TextEditingController _transModelSearchCtrl = TextEditingController();
  final TextEditingController _transAskCtrl = TextEditingController();
  List<TranslationModelSpec> _transModelResults = translationModelCatalog;
  bool _searchingTransModels = false;
  String? _installingTransModelId;
  String _installTransStatus = '';
  double? _installTransProgress;
  bool _cancelTransInstall = false;
  String? _installTransError;

  bool _transAskOpen = false;
  bool _transAskBusy = false;
  bool _transAskCancelling = false;
  int _transAskRequestId = 0;
  TranslationAdvisorAnswer? _transAskAnswer;
  String? _transAskError;

  @override
  void dispose() {
    if (_transAskBusy) {
      model.services.askAi.cancel();
    }
    _transModelSearchCtrl.dispose();
    _transAskCtrl.dispose();
    super.dispose();
  }

  void _cancelTransAsk({bool closePanel = false}) {
    if (_transAskBusy) {
      _transAskRequestId++;
      model.services.askAi.cancel();
      setState(() {
        _transAskCancelling = true;
        if (closePanel) _transAskOpen = false;
      });
    } else if (closePanel) {
      setState(() => _transAskOpen = false);
    }
  }

  Future<void> _runTransAsk(RadioAiHelper? helper) async {
    if (helper == null || _transAskBusy || _transAskCancelling) return;
    final sourceLang = settings['translation_source_lang'] as String? ?? 'auto';
    final targetLang = settings['translation_target_lang'] as String? ?? 'en';
    final currentHelperId = normalizeAiHelperSetting(settings['translation_helper_id']);
    final userText = _transAskCtrl.text.trim();
    final prompt = buildTranslationAdvisorPrompt(
      userPrompt: userText.isNotEmpty
          ? userText
          : trf(
              'Recommend and install the best local translation model and Whisper speech model for {0} to {1}.',
              [sourceLang, targetLang],
            ),
      sourceLang: sourceLang,
      targetLang: targetLang,
      currentHelperId: currentHelperId,
      readyHelpers: model.readyAiHelpers,
      whisperReady: _whisperStatus.ready,
      languageCode: currentLanguage,
    );
    final requestId = ++_transAskRequestId;
    setState(() {
      _transAskOpen = true;
      _transAskBusy = true;
      _transAskCancelling = false;
      _transAskError = null;
    });
    try {
      final raw = await model.services.askAi.askRaw(
        helperId: helper.id,
        helperName: helper.name,
        prompt: prompt,
      );
      if (!mounted) return;
      if (requestId != _transAskRequestId) {
        setState(() {
          _transAskBusy = false;
          _transAskCancelling = false;
        });
        return;
      }
      final parsed = parseTranslationAdvisorAnswer(
        raw,
        helperName: helper.name,
        readyHelpers: model.readyAiHelpers,
      );
      setState(() {
        _transAskAnswer = parsed;
        _transAskBusy = false;
        _transAskCancelling = false;
      });
    } catch (e) {
      if (!mounted) return;
      if (requestId != _transAskRequestId) {
        setState(() {
          _transAskBusy = false;
          _transAskCancelling = false;
        });
        return;
      }
      setState(() {
        _transAskError = '$e';
        _transAskBusy = false;
        _transAskCancelling = false;
      });
    }
  }

  void _applyTransAdvisorAction(TranslationAdvisorAction action) {
    switch (action.type) {
      case TranslationAdvisorActionType.selectHelper:
        if (model.readyAiHelpers.any((h) => h.id == action.value)) {
          onSetting('translation_helper_id', action.value);
        }
      case TranslationAdvisorActionType.installTranslationModel:
        final spec = translationModelCatalog.cast<TranslationModelSpec?>().firstWhere(
              (s) => s!.id.toLowerCase() == action.value.toLowerCase(),
              orElse: () => null,
            ) ??
            TranslationModelSpec(
              id: action.value,
              label: action.value,
              description: tr('Pull directly from Ollama / Hugging Face'),
              sizeLabel: '',
              source: 'ollama',
            );
        unawaited(_installTransModel(spec));
      case TranslationAdvisorActionType.installWhisperModel:
        final spec = whisperModelCatalog.cast<WhisperModelSpec?>().firstWhere(
              (w) => w!.id == action.value,
              orElse: () => null,
            );
        if (spec != null) {
          unawaited(_downloadWhisperModel(spec));
        }
    }
  }

  Future<void> _searchTransModels() async {
    final q = _transModelSearchCtrl.text.trim();
    if (q.isEmpty) {
      setState(() {
        _transModelResults = translationModelCatalog;
        _searchingTransModels = false;
      });
      return;
    }
    setState(() => _searchingTransModels = true);
    try {
      final results = await searchTranslationModels(q);
      if (!mounted) return;
      setState(() {
        _transModelResults = results;
        _searchingTransModels = false;
      });
    } on Object {
      if (!mounted) return;
      setState(() => _searchingTransModels = false);
    }
  }

  Future<void> _installTransModel(TranslationModelSpec spec) async {
    if (_installingTransModelId != null) return;
    setState(() {
      _installingTransModelId = spec.id;
      _installTransStatus = tr('Connecting to Ollama…');
      _installTransProgress = null;
      _cancelTransInstall = false;
      _installTransError = null;
    });
    try {
      await pullOllamaTranslationModel(
        spec.id,
        onProgress: (p) {
          if (!mounted) return;
          setState(() {
            _installTransStatus = p.status;
            _installTransProgress = p.fraction;
          });
        },
        isCancelled: () => _cancelTransInstall || !mounted,
      );
      if (!mounted) return;
      await model.refreshAiHelpers();
      if (!mounted) return;
      final installedHelperId = 'ollama:${spec.id}';
      if (model.readyAiHelpers.any((h) => h.id == installedHelperId)) {
        onSetting('translation_helper_id', installedHelperId);
      }
      setState(() {
        _installingTransModelId = null;
        _installTransStatus = '';
        _installTransProgress = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _installingTransModelId = null;
        _installTransStatus = '';
        _installTransProgress = null;
        _installTransError = _cancelTransInstall
            ? null
            : e.toString().replaceFirst('Bad state: ', '');
      });
    }
  }

  Future<void> _downloadWhisperModel(WhisperModelSpec spec) async {
    if (_downloadingModelId != null) return;
    setState(() {
      _downloadingModelId = spec.id;
      _downloadProgress = 0.0;
      _cancelModelDownload = false;
      _downloadError = null;
    });
    try {
      await downloadWhisperModel(
        spec,
        onProgress: (p) {
          if (mounted) setState(() => _downloadProgress = p);
        },
        isCancelled: () => _cancelModelDownload || !mounted,
      );
      if (!mounted) return;
      setState(() {
        _downloadingModelId = null;
        _whisperStatus = detectWhisperSetup();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloadingModelId = null;
        _downloadError = _cancelModelDownload ? null : e.toString();
      });
    }
  }
  String? _copiedCmd;

  @override
  void initState() {
    super.initState();
    if (widget.initialCategory != null &&
        widget.initialCategory!.isNotEmpty) {
      _selectedCategory = widget.initialCategory!;
    }
    // Pure filesystem checks only: never execute yt-dlp while YouTube is off.
    _ytDlpStatus = detectYtDlpOnPath();
    _whisperStatus = detectWhisperSetup();
    if (widget.settings['youtube_enabled'] == true && _ytDlpStatus.installed) {
      unawaited(_checkYtDlpVersion());
    }
  }

  @override
  void didUpdateWidget(covariant RadioSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialCategory != null &&
        widget.initialCategory != oldWidget.initialCategory &&
        widget.initialCategory!.isNotEmpty) {
      _selectedCategory = widget.initialCategory!;
    }
  }

  Future<void> _checkYtDlpVersion() async {
    if (_probingYtDlp) return;
    setState(() => _probingYtDlp = true);
    final res = await probeYtDlpVersion();
    if (!mounted) return;
    setState(() {
      _ytDlpStatus = res;
      _probingYtDlp = false;
    });
  }

  void _recheckTools({bool probeVersion = false}) {
    setState(() {
      _ytDlpStatus = detectYtDlpOnPath();
      _whisperStatus = detectWhisperSetup();
    });
    if (probeVersion && _ytDlpStatus.installed) {
      unawaited(_checkYtDlpVersion());
    }
  }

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
    final mapShowPodcasts = settings['map_show_podcasts'] != false;
    final youtubeEnabled = settings['youtube_enabled'] == true;
    final transSource = settings['translation_source_lang'] as String? ?? 'auto';
    final transTarget = settings['translation_target_lang'] as String? ?? 'en';
    final transHelper = normalizeAiHelperSetting(settings['translation_helper_id']);
    final f12 = settings['screenshot_key'] != false;
    final startSmallView = settings['start_small_view'] == true;
    final rawDefaultView = settings['default_view'] as String?;
    final defaultView = (rawDefaultView == 'widget' ||
            rawDefaultView == 'small' ||
            rawDefaultView == 'full')
        ? rawDefaultView!
        : (startSmallView ? 'small' : 'full');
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
    // saved favorites only go to a helper the user approved (the approval names it)
    final activeConsentKey = aiHelperConsentKey(activeHelper);
    final showFavConfirm =
        !aiTypedOnly &&
        !aiShareFavorites &&
        activeHelper != null &&
        activeConsentKey.isNotEmpty &&
        _pendingFavConfirmKey != null &&
        _pendingFavConfirmKey == activeConsentKey;
    final readyHelpers = model.readyAiHelpers;
    final helpersReady = model.aiHelpersLoaded && !model.aiHelpersLoading;
    final sharedHelper = normalizeAiHelperSetting(model.sharedAiHelper);
    final autoResolved = resolveRadioAiHelper(
      sharedHelper: sharedHelper,
      helpers: readyHelpers,
    );
    final autoLabel = autoResolved != null
        ? trf('Automatic ({0})', [
            autoResolved.name,
          ])
        : (helpersReady && sharedHelper.isNotEmpty
              ? trf('{0} (not available)', [sharedHelper])
              : tr('Automatic'));
    final baseHelperChoices = <(String, String)>[
      ('', autoLabel),
      for (final h in readyHelpers) (h.id, h.name),
    ];
    final aiHelperChoices = <(String, String)>[...baseHelperChoices];
    if (aiHelperValue.isNotEmpty &&
        !aiHelperChoices.any((c) => c.$1 == aiHelperValue)) {
      aiHelperChoices.add((
        aiHelperValue,
        helpersReady
            ? trf('{0} (not available)', [aiHelperValue])
            : aiHelperValue,
      ));
    }
    final transHelperChoices = <(String, String)>[...baseHelperChoices];
    if (transHelper.isNotEmpty &&
        !transHelperChoices.any((c) => c.$1 == transHelper)) {
      transHelperChoices.add((
        transHelper,
        helpersReady ? trf('{0} (not available)', [transHelper]) : transHelper,
      ));
    }
    final installedOllamaIds = {
      for (final h in readyHelpers)
        if (h.id.startsWith('ollama:')) h.id.substring(7).toLowerCase(),
    };
    final readyNames = [for (final h in readyHelpers) h.name];
    final readyText = model.aiHelpersLoading
        ? tr('Checking AI helpers…')
        : (readyNames.isEmpty
              ? tr(
                  'No AI helper ready. Sign in to an AI CLI agent or start llama-server, LM Studio or Ollama.',
                )
              : trf('Ready: {0}', [readyNames.join(', ')]));
    final aiStatusLines = [
      readyText,
      // llama-server runs, but its models.ini lists no model file: not ready, never Automatic
      if (!model.aiHelpersLoading && model.llamaNoModelsText != null)
        model.llamaNoModelsText!,
    ];
    final aiStatusDescription = aiStatusLines.join('\n');

    final sourceText = switch (model.catalogSource) {
      CatalogSource.live => tr('Live directory'),
      CatalogSource.cache => tr('Cached directory'),
      CatalogSource.seed => tr('Built-in starter list'),
    };

    final categories = <({String id, String label, IconData icon})>[
      (id: 'window', label: tr('Window'), icon: Icons.tune_rounded),
      (id: 'map', label: tr('Map & Directory'), icon: Icons.public_rounded),
      (
        id: 'podcasts',
        label: tr('Podcasts & YouTube'),
        icon: Icons.podcasts_rounded,
      ),
      (
        id: 'translation',
        label: tr('Live Translation'),
        icon: Icons.translate_rounded,
      ),
      (id: 'ai', label: tr('AI'), icon: Icons.auto_awesome_rounded),
      if (widget.updater != null)
        (
          id: 'updates',
          label: tr('Updates'),
          icon: Icons.system_update_rounded,
        ),
    ];
    final activeCategory = categories.any((c) => c.id == _selectedCategory)
        ? _selectedCategory
        : categories.first.id;
    final activeCategoryLabel = categories
        .firstWhere((c) => c.id == activeCategory)
        .label;

    final sectionWindow = SettingsSection(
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
                  SettingsChoice<String>(
                    key: const ValueKey('settings-skin'),
                    title: tr('App skin'),
                    description: tr(
                      'Visual accent for cards and borders; Follow Maprisma uses the global skin, Native keeps your desktop theme untouched.',
                    ),
                    value: normalizeAppSkin(settings[skinKey] as String?),
                    choices: [
                      for (final s in perAppSkins) (s, skinLabel(s, tr)),
                    ],
                    swatch: (s) => skinStyle(s)?.accent,
                    onChanged: (v) => onSetting(skinKey, v),
                  ),
                  SettingsToggle(
                    title: tr('F12 takes a screenshot'),
                    description: tr(
                      'Saves the window into Pictures/Maprisma Radio',
                    ),
                    value: f12,
                    onChanged: (v) => onSetting('screenshot_key', v),
                  ),
                  SettingsChoice<String>(
                    key: const ValueKey('settings-default-view'),
                    title: tr('Default view'),
                    description: tr(
                      'Choose whether to open the full workspace, the compact Widget player, or the mini-player',
                    ),
                    value: defaultView,
                    choices: [
                      ('full', tr('Full app')),
                      ('widget', tr('Widget player')),
                      ('small', tr('Mini-player')),
                    ],
                    onChanged: (v) {
                      onSetting('default_view', v);
                      onSetting('start_small_view', v == 'small');
                    },
                  ),
                  SettingsToggle(
                    key: const ValueKey('settings-start-small-view'),
                    title: tr('Start in small view'),
                    description: tr(
                      'Open as a compact mini-player without the map, view tabs, or genre bar',
                    ),
                    value: startSmallView,
                    onChanged: (v) {
                      onSetting('start_small_view', v);
                      onSetting('default_view', v ? 'small' : 'full');
                    },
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
              );
    final sectionMap = SettingsSection(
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
              );
    final sectionGuides = GuideUpdatesSection(guides: model.guides);
    final sectionPodcasts = SettingsSection(
      title: tr('Podcasts & YouTube'),
                children: [
                  SettingsToggle(
                    key: const ValueKey('settings-map-podcasts'),
                    title: tr('Show podcast hubs on the map'),
                    description: tr(
                      'Display violet podcast studio hubs and located subscriptions on the 3D globe and continent maps',
                    ),
                    value: mapShowPodcasts,
                    onChanged: (v) => onSetting('map_show_podcasts', v),
                  ),
                  SettingsToggle(
                    key: const ValueKey('settings-youtube-enabled'),
                    title: tr('Enable YouTube audio channels'),
                    description: tr(
                      'Follow public YouTube channels via Atom feeds (no API key) in the Podcasts tab and play audio-only through yt-dlp + mpv',
                    ),
                    value: youtubeEnabled,
                    onChanged: (v) {
                      onSetting('youtube_enabled', v);
                      if (v) _recheckTools(probeVersion: true);
                    },
                  ),
                  SettingsRow(
                    key: const ValueKey('settings-ytdlp-status'),
                    title: tr('yt-dlp tool (for YouTube audio)'),
                    description: _ytDlpStatus.installed
                        ? (_ytDlpStatus.version != null
                              ? trf('Installed (version {0}) — ready for YouTube audio', [
                                  _ytDlpStatus.version!,
                                ])
                              : tr('Installed on PATH — ready for YouTube audio'))
                        : tr(
                            'Not installed yet. Install yt-dlp with your package manager to enable YouTube audio playback.',
                          ),
                    trailing: OutlinedButton.icon(
                      onPressed: _probingYtDlp
                          ? null
                          : () => _recheckTools(probeVersion: true),
                      icon: _probingYtDlp
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              _ytDlpStatus.installed
                                  ? Icons.check_circle_outline_rounded
                                  : Icons.refresh_rounded,
                              size: 16,
                            ),
                      label: Text(tr('Check')),
                    ),
                  ),
                  if (!_ytDlpStatus.installed)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: scheme.outlineVariant.withValues(alpha: 0.5),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              tr('How to install yt-dlp'),
                              style: theme.textTheme.labelLarge?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 6),
                            for (final item in ytDlpInstallCommands)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 2),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: 165,
                                      child: Text(
                                        item.distro,
                                        style: theme.textTheme.bodySmall?.copyWith(
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: SelectableText(
                                        item.command,
                                        style: theme.textTheme.bodySmall?.copyWith(
                                          fontFamily: 'monospace',
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: tr('Copy'),
                                      visualDensity: VisualDensity.compact,
                                      iconSize: 15,
                                      icon: Icon(
                                        _copiedCmd == item.command
                                            ? Icons.check_rounded
                                            : Icons.copy_rounded,
                                      ),
                                      onPressed: () {
                                        unawaited(
                                          Clipboard.setData(
                                            ClipboardData(text: item.command),
                                          ),
                                        );
                                        setState(() => _copiedCmd = item.command);
                                      },
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
    final sectionTranslation = SettingsSection(
      title: tr('Live & Podcast Translation'),
                children: [
                  SettingsChoice<String>(
                    key: const ValueKey('settings-trans-source'),
                    title: tr('Source language'),
                    description: tr(
                      'Language spoken on the radio station or podcast (Auto-detect works for 99+ languages)',
                    ),
                    value: transSource,
                    choices: [
                      ('auto', tr('Auto-detect')),
                      ('ja', tr('Japanese')),
                      ('en', tr('English')),
                      ('de', tr('German')),
                      ('fr', tr('French')),
                      ('es', tr('Spanish')),
                      ('it', tr('Italian')),
                      ('pt', tr('Portuguese')),
                      ('nl', tr('Dutch')),
                      ('pl', tr('Polish')),
                      ('ko', tr('Korean')),
                      ('zh', tr('Chinese')),
                    ],
                    onChanged: (v) => onSetting('translation_source_lang', v),
                  ),
                  SettingsChoice<String>(
                    key: const ValueKey('settings-trans-target'),
                    title: tr('Target language'),
                    description: tr('Language to translate captions and transcripts into'),
                    value: transTarget,
                    choices: [
                      ('en', tr('English')),
                      ('de', tr('German')),
                      ('fr', tr('French')),
                      ('es', tr('Spanish')),
                      ('it', tr('Italian')),
                      ('pt', tr('Portuguese')),
                      ('nl', tr('Dutch')),
                      ('pl', tr('Polish')),
                      ('ja', tr('Japanese')),
                    ],
                    onChanged: (v) => onSetting('translation_target_lang', v),
                  ),
                  SettingsChoice<String>(
                    key: const ValueKey('settings-trans-helper'),
                    title: tr('Translation engine (local LLM or agent)'),
                    description: tr(
                      'Choose any installed local model server (llama.cpp, Ollama, LM Studio) or online/CLI agent (Antigravity, Pi, Claude Code, Gemini CLI).',
                    ),
                    value: transHelper,
                    choices: transHelperChoices,
                    onChanged: (v) => onSetting('translation_helper_id', v),
                  ),
                  Padding(
                    key: const ValueKey('settings-trans-model-installer'),
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tr('Search & install local translation model (Ollama / Hugging Face GGUF)'),
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                key: const ValueKey('settings-trans-model-search'),
                                controller: _transModelSearchCtrl,
                                decoration: InputDecoration(
                                  isDense: true,
                                  hintText: tr(
                                    'Search e.g. translategemma, qwen2.5, gemma3, or Hugging Face GGUF…',
                                  ),
                                  prefixIcon: const Icon(
                                    Icons.search_rounded,
                                    size: 18,
                                  ),
                                  border: const OutlineInputBorder(),
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8,
                                  ),
                                ),
                                onChanged: (val) {
                                  if (val.trim().isEmpty) {
                                    setState(
                                      () => _transModelResults =
                                          translationModelCatalog,
                                    );
                                  }
                                },
                                onSubmitted: (_) => unawaited(_searchTransModels()),
                              ),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton.icon(
                              key: const ValueKey('settings-trans-model-search-btn'),
                              onPressed: _searchingTransModels
                                  ? null
                                  : () => unawaited(_searchTransModels()),
                              icon: _searchingTransModels
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.search_rounded, size: 16),
                              label: Text(tr('Search')),
                            ),
                            if (readyHelpers.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              FilledButton.tonalIcon(
                                key: const ValueKey('settings-trans-ask-ai-btn'),
                                onPressed: () => setState(() => _transAskOpen = !_transAskOpen),
                                icon: const Icon(Icons.auto_awesome, size: 16),
                                label: Text(tr('Ask AI')),
                              ),
                            ],
                          ],
                        ),
                        if (readyHelpers.isNotEmpty && _transAskOpen) ...[
                          const SizedBox(height: 10),
                          Container(
                            key: const ValueKey('settings-trans-ask-ai-panel'),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: scheme.outlineVariant),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(Icons.auto_awesome, size: 16, color: scheme.primary),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        activeHelper != null
                                            ? trf('Ask AI · {0}', [aiDestinationLabel(activeHelper)])
                                            : tr('Ask AI'),
                                        style: theme.textTheme.labelLarge,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: tr('Close'),
                                      visualDensity: VisualDensity.compact,
                                      icon: const Icon(Icons.close, size: 16),
                                      onPressed: () => _cancelTransAsk(closePanel: true),
                                    ),
                                  ],
                                ),
                                if (activeHelper != null)
                                  Text(
                                    aiForwardingWarning(activeHelper),
                                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                                  )
                                else
                                  Text(
                                    tr('Your configured AI helper is not available right now. Choose an available helper in Settings › AI to continue.'),
                                    key: const ValueKey('settings-trans-ask-ai-unavailable'),
                                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
                                  ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      child: TextField(
                                        key: const ValueKey('settings-trans-ask-ai-input'),
                                        controller: _transAskCtrl,
                                        enabled: activeHelper != null && !_transAskBusy && !_transAskCancelling,
                                        decoration: InputDecoration(
                                          isDense: true,
                                          hintText: tr('Ask for faster, smaller, or more accurate translation models…'),
                                          border: const OutlineInputBorder(),
                                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                        ),
                                        onSubmitted: (_) => unawaited(_runTransAsk(activeHelper)),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    if (_transAskBusy || _transAskCancelling)
                                      OutlinedButton(
                                        key: const ValueKey('settings-trans-ask-ai-cancel'),
                                        onPressed: _transAskCancelling ? null : () => _cancelTransAsk(),
                                        child: Text(_transAskCancelling ? tr('Cancelling…') : tr('Cancel')),
                                      )
                                    else
                                      FilledButton(
                                        key: const ValueKey('settings-trans-ask-ai-submit'),
                                        onPressed: activeHelper != null
                                            ? () => unawaited(_runTransAsk(activeHelper))
                                            : null,
                                        child: Text(tr('Ask')),
                                      ),
                                  ],
                                ),
                                if (_transAskBusy || _transAskCancelling) ...[
                                  const SizedBox(height: 8),
                                  const LinearProgressIndicator(),
                                ],
                                if (_transAskError case final err?) ...[
                                  const SizedBox(height: 8),
                                  Text(err, style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
                                ],
                                if (_transAskAnswer case final answer?) ...[
                                  if (answer.text.isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    SelectableText(
                                      answer.text,
                                      key: const ValueKey('settings-trans-ask-ai-answer'),
                                      style: theme.textTheme.bodyMedium,
                                    ),
                                  ],
                                  if (answer.actions.isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 6,
                                      children: [
                                        for (final action in answer.actions)
                                          OutlinedButton.icon(
                                            onPressed: _installingTransModelId != null || _downloadingModelId != null
                                                ? null
                                                : () => _applyTransAdvisorAction(action),
                                            icon: Icon(
                                              action.type == TranslationAdvisorActionType.selectHelper
                                                  ? Icons.check_circle_outline
                                                  : Icons.download_outlined,
                                              size: 16,
                                            ),
                                            label: Text(action.label),
                                          ),
                                      ],
                                    ),
                                  ],
                                ],
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            for (final spec in _transModelResults.take(8))
                              Builder(
                                builder: (context) {
                                  final isInstalled = installedOllamaIds.contains(
                                    spec.id.toLowerCase(),
                                  );
                                  final isPulling =
                                      _installingTransModelId == spec.id;
                                  return Tooltip(
                                    message: '${spec.id}\n${spec.description}',
                                    child: ActionChip(
                                      avatar: Icon(
                                        isInstalled
                                            ? Icons.check_circle_outline_rounded
                                            : (isPulling
                                                  ? Icons.downloading_rounded
                                                  : Icons.download_rounded),
                                        size: 16,
                                      ),
                                      label: Text(
                                        isInstalled
                                            ? '${spec.label} (${tr('Installed')})'
                                            : '${spec.label} (${spec.sizeLabel})',
                                      ),
                                      onPressed: _installingTransModelId != null
                                          ? null
                                          : isInstalled
                                          ? () => onSetting(
                                                'translation_helper_id',
                                                'ollama:${spec.id}',
                                              )
                                          : () => unawaited(
                                                _installTransModel(spec),
                                              ),
                                    ),
                                  );
                                },
                              ),
                          ],
                        ),
                        if (_installingTransModelId != null) ...[
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '$_installingTransModelId · $_installTransStatus',
                                      style: theme.textTheme.bodySmall,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 4),
                                    LinearProgressIndicator(
                                      value: _installTransProgress,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              TextButton(
                                onPressed: () => setState(
                                  () => _cancelTransInstall = true,
                                ),
                                child: Text(tr('Cancel')),
                              ),
                            ],
                          ),
                        ],
                        if (_installTransError != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            _installTransError!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.error,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  SettingsRow(
                    key: const ValueKey('settings-whisper-status'),
                    title: tr('Speech recognition (Whisper)'),
                    description: _whisperStatus.ready
                        ? trf('Ready — {0} local model(s) found (shared with Maprisma Dictation)', [
                            _whisperStatus.modelPaths.length,
                          ])
                        : tr(
                            'Install Maprisma Dictation or place a multilingual ggml-*.bin Whisper model in ~/.local/share/maprisma/whisper/models to transcribe any language locally.',
                          ),
                    trailing: OutlinedButton.icon(
                      onPressed: () => _recheckTools(),
                      icon: Icon(
                        _whisperStatus.ready
                            ? Icons.check_circle_outline_rounded
                            : Icons.refresh_rounded,
                        size: 16,
                      ),
                      label: Text(tr('Re-check')),
                    ),
                  ),
                  if (!_whisperStatus.hasModel || _downloadingModelId != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tr('One-click multilingual Whisper model download'),
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              for (final spec in whisperModelCatalog)
                                ActionChip(
                                  avatar: const Icon(
                                    Icons.download_rounded,
                                    size: 16,
                                  ),
                                  label: Text('${spec.filename} (${spec.sizeLabel})'),
                                  onPressed: _downloadingModelId != null
                                      ? null
                                      : () => unawaited(
                                            _downloadWhisperModel(spec),
                                          ),
                                ),
                            ],
                          ),
                          if (_downloadingModelId != null) ...[
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: LinearProgressIndicator(
                                    value: _downloadProgress > 0
                                        ? _downloadProgress
                                        : null,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                TextButton(
                                  onPressed: () => setState(
                                    () => _cancelModelDownload = true,
                                  ),
                                  child: Text(tr('Cancel')),
                                ),
                              ],
                            ),
                          ],
                          if (_downloadError != null) ...[
                            const SizedBox(height: 6),
                            Text(
                              _downloadError!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.error,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              );
    final sectionAi = SettingsSection(
      title: tr('AI'),
                children: [
                  SettingsChoice<String>(
                    key: const ValueKey('settings-ai-enabled'),
                    title: tr('Ask AI'),
                    description: tr(
                      'Topics scout, station finder, now playing context, and listening briefings via an AI agent or a model server (llama-server, LM Studio, Ollama)',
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
                      'Choose an AI agent or a model server (llama-server, LM Studio, Ollama). Automatic takes llama-server or LM Studio first, then Ollama, then an AI agent. Any of them may pass a question on to other services; Maprisma Radio cannot check this.',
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
                      'Display a closable note about plan limits and API tokens on the Ask AI screen when using an AI agent',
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
                    // never a model server (0.9.11): the switch is off and says why
                    description: activeHelper != null && !radioHelperTakesPrivateData(activeHelper.id)
                        ? tr(
                            'Saved favorites are never sent to a model server: what answers at its address cannot be identified.',
                          )
                        : tr(
                            'Saved favorites are only sent to an AI helper you approved for them. The approval names the helper; another helper asks again.',
                          ),
                    value: aiShareFavorites,
                    onChanged: (aiTypedOnly || activeConsentKey.isEmpty)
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
                      child: FavoritesApprovalCard(
                        keyPrefix: 'settings-ai',
                        helper: activeHelper,
                        onCancel: () =>
                            setState(() => _pendingFavConfirmKey = null),
                        onApprove: () {
                          setState(() => _pendingFavConfirmKey = null);
                          onSetting('ai_share_favorites', true);
                        },
                      ),
                    ),
                ],
              );
    final footerAttribution = Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(
        tr(
          'Station metadata by radio-browser.info · Map tiles by OpenStreetMap, Esri & OpenTopoMap, no API key needed · Borders by Natural Earth (Public Domain)',
        ),
        style: theme.textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
    );

    final activeChildren = switch (activeCategory) {
      'window' => <Widget>[sectionWindow],
      'map' => <Widget>[sectionMap, sectionGuides, footerAttribution],
      'podcasts' => <Widget>[sectionPodcasts],
      'translation' => <Widget>[sectionTranslation],
      'ai' => <Widget>[sectionAi],
      'updates' => <Widget>[
        if (widget.updater case final updater?)
          UpdateSettingsSection(
            updater: updater,
            language: currentLanguage,
          ),
      ],
      _ => <Widget>[sectionWindow],
    };

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 16, 6),
          child: Row(
            children: [
              TextButton.icon(
                key: const ValueKey('settings-back'),
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: Text(tr('Back')),
              ),
              const SizedBox(width: 8),
              Text(
                tr('Settings'),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final isCompact = constraints.maxWidth < 860;
              final content = SettingsPage(
                title: activeCategoryLabel,
                children: activeChildren,
              );
              if (isCompact) {
                return Column(
                  children: [
                    SingleChildScrollView(
                      key: const ValueKey('settings-compact-nav'),
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                      child: Row(
                        children: [
                          for (final cat in categories)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ChoiceChip(
                                key: ValueKey('settings-nav-${cat.id}'),
                                avatar: Icon(cat.icon, size: 16),
                                label: Text(cat.label),
                                selected: cat.id == activeCategory,
                                onSelected: (_) => setState(
                                  () => _selectedCategory = cat.id,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(child: content),
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    key: const ValueKey('settings-sidebar-nav'),
                    width: 214,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(12, 8, 8, 16),
                      children: [
                        for (final cat in categories)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: ListTile(
                              key: ValueKey('settings-nav-${cat.id}'),
                              dense: true,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              selected: cat.id == activeCategory,
                              selectedTileColor: scheme.primaryContainer
                                  .withValues(alpha: 0.45),
                              leading: Icon(
                                cat.icon,
                                size: 18,
                                color: cat.id == activeCategory
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                              ),
                              title: Text(
                                cat.label,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: cat.id == activeCategory
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: () => setState(
                                () => _selectedCategory = cat.id,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(child: content),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}
