import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'radio_model.dart';

/// One continent row while it updates (or after it failed).
class GuideRowStatus {
  const GuideRowStatus({this.busy = false, this.progress = '', this.error});
  final bool busy;
  final String progress;
  final String? error;
}

/// Translated text for a failed check / update.
String guideErrorText(Object error) {
  if (error is! GuideUpdateException) return tr('The update failed. Nothing was changed.');
  return switch (error.kind) {
    GuideErrorKind.notConfigured => tr('Guide updates are not set up in this build.'),
    GuideErrorKind.offline => tr('Could not reach the update server. Check the connection and try again.'),
    GuideErrorKind.signature => tr('The list signature is invalid. Nothing was changed.'),
    GuideErrorKind.rollback => tr('The offered list is older than the installed one. Nothing was changed.'),
    GuideErrorKind.hash => tr('A downloaded list does not match its signed checksum. The previous list stays.'),
    GuideErrorKind.invalid => tr('The downloaded list is invalid. Nothing was changed.'),
    GuideErrorKind.cancelled => tr('Cancelled.'),
  };
}

/// Settings › "Programme guides & stations": signed per-continent guide lists and the
/// continent station refresh (SPEC §10). Network only on the user's clicks.
class GuideUpdates extends ChangeNotifier {
  GuideUpdates(this.model);

  final RadioModel model;

  GuideState _state = const GuideState();
  GuideIndex? _index;
  bool _checking = false;
  String? _checkError;
  bool _updatingAll = false;
  final Map<String, GuideRowStatus> _rows = {};
  final Set<String> _cancelled = {};
  bool _disposed = false;

  GuideStore get store => model.services.guides;
  GuideState get state => _state;

  /// The index of the last "Check for updates" (null: not checked in this session).
  GuideIndex? get index => _index;
  bool get checking => _checking;
  String? get checkError => _checkError;
  bool get updatingAll => _updatingAll;
  bool get busy => _checking || _updatingAll || _rows.values.any((r) => r.busy);
  GuideRowStatus row(String continent) => _rows[continent] ?? const GuideRowStatus();

  /// Only known after a check: the signed index lists another file than the installed one.
  bool updateAvailable(String continent) {
    final e = _index?.continents[continent];
    return e != null && e.sha256 != _state.of(continent).sha256;
  }

  /// Registry stations with a programme guide for [continent] (0 when switched off).
  int guideCount(String continent) => [
    for (final s in model.programmes.registry.stations)
      if (registryContinent(s) == continent) s,
  ].length;

  /// Stations of [continent] in the station list.
  int stationCount(String continent) => [
    for (final s in model.allStations)
      if (continentForStation(s.countryCode, s.lat, s.lon) == continent) s,
  ].length;

  /// Last update of the list or the stations (epoch seconds, 0 = never).
  int updatedAt(String continent) {
    final c = _state.of(continent);
    return c.updatedAt > c.stationsUpdatedAt ? c.updatedAt : c.stationsUpdatedAt;
  }

  /// Reads `state.json` and the installed lists and applies them (app start, no network).
  void load() {
    _state = store.readState();
    _apply();
  }

  void _apply() {
    final svc = model.programmes;
    svc.registry = effectiveProgrammeRegistry(ProgrammeRegistry.builtIn, store.loadInstalled(state: _state), _state);
    svc.disabledContinents = {
      for (final id in guideContinents)
        if (!_state.of(id).enabled) id,
    };
  }

  void _set(String continent, GuideRowStatus s) {
    _rows[continent] = s;
    if (!_disposed) notifyListeners();
  }

  /// Guides on or off for [continent] (off: no guides there at all).
  void setEnabled(String continent, bool enabled) {
    try {
      _state = store.setEnabled(continent, enabled);
    } on Object {
      return;
    }
    _apply();
    notifyListeners();
  }

  /// "Check for updates": index + signature only.
  Future<void> checkForUpdates() async {
    if (_checking) return;
    _checking = true;
    _checkError = null;
    notifyListeners();
    try {
      _index = await store.checkIndex();
    } on Object catch (e) {
      _checkError = guideErrorText(e);
    } finally {
      _checking = false;
      if (!_disposed) notifyListeners();
    }
  }

  void cancel(String continent) {
    if (row(continent).busy) _cancelled.add(continent);
  }

  /// Update all: one continent after the other (Cancel stops the running one and the rest).
  Future<void> updateAll() async {
    if (_updatingAll) return;
    _updatingAll = true;
    notifyListeners();
    try {
      // the signed index once for all continents
      GuideIndex? index;
      var skipList = !store.configured;
      if (!skipList) {
        try {
          index = _index = await store.checkIndex();
          _checkError = null;
        } on Object catch (e) {
          _checkError = guideErrorText(e);
          skipList = true;
        }
        if (!_disposed) notifyListeners();
      }
      for (var i = 0; i < guideContinents.length; i++) {
        if (_disposed || _cancelled.remove('*')) break;
        final stations = await update(guideContinents[i], known: index, skipList: skipList);
        if (_cancelled.remove('*')) break;
        if (stations == GuideErrorKind.offline) {
          // the station directory is not reachable: do not try the other continents
          for (final rest in guideContinents.skip(i + 1)) {
            _set(rest, GuideRowStatus(error: guideErrorText(const GuideUpdateException(GuideErrorKind.offline))));
          }
          break;
        }
      }
    } finally {
      _updatingAll = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// Stops Update all after the running continent.
  void cancelAll() {
    _cancelled.add('*');
    for (final id in guideContinents) {
      cancel(id);
    }
  }

  /// Update of one continent: its signed guide list (when the index has one), then its
  /// stations from the station directory. A failed list step is reported but does not
  /// stop the station refresh (the previous list stays).
  /// Returns the failure of the station step (null: stations updated).
  Future<GuideErrorKind?> update(String continent, {GuideIndex? known, bool skipList = false}) async {
    if (row(continent).busy) return null;
    _cancelled.remove(continent);
    final name = tr(viewTabFromId(continent).labelKey);
    bool stop() => _disposed || _cancelled.contains(continent);
    _set(continent, GuideRowStatus(busy: true, progress: tr('Checking the signed list…')));
    String? listError;
    try {
      if (store.configured && !skipList) {
        try {
          final index = _index = known ?? await store.checkIndex();
          _checkError = null;
          if (stop()) throw const GuideUpdateException(GuideErrorKind.cancelled);
          if (index.continents.containsKey(continent)) {
            _set(continent, GuideRowStatus(busy: true, progress: tr('Downloading the programme guide list…')));
            await store.installContinent(continent, index);
            _state = store.readState();
            _apply();
          }
        } on Object catch (e) {
          if (stop()) rethrow;
          listError = guideErrorText(e);
        }
      }
      if (stop()) throw const GuideUpdateException(GuideErrorKind.cancelled);
      final result = await refreshContinentStations(
        continent: continent,
        client: model.services.client,
        fetchCountry: model.services.fetchCountryStations,
        onProgress: (done, total) =>
            _set(continent, GuideRowStatus(busy: true, progress: trf('{0}: stations {1}/{2}…', [name, done, total]))),
        cancelled: stop,
      );
      store.recordStations(continent, result.stations);
      _state = store.readState();
      model.reloadStationCache();
      _set(continent, GuideRowStatus(error: listError));
      return null;
    } on Object catch (e) {
      _state = store.readState();
      final text = guideErrorText(e);
      final alone = listError == null || listError == text || stop();
      _set(continent, GuideRowStatus(error: alone ? text : '$listError $text'));
      return e is GuideUpdateException ? e.kind : GuideErrorKind.invalid;
    } finally {
      _cancelled.remove(continent);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
