import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../l10n/l10n.dart';
import '../../services/cloud_sync_service.dart';
import '../../services/storage_service.dart';
import '../../services/sync_client.dart';
import '../../services/sync_crypto.dart';
import '../../utils/tv_theme.dart';
import '../../widgets/settings_scaffold.dart';
import '../../widgets/settings_section.dart';
import '../../widgets/tv_menu_tile.dart';
import '../../widgets/tv_text_field_gate.dart';

/// Household sync between this home's TVs: no account, no sign-in.
///
/// One TV creates the household and shows a 16-digit link code; the others
/// type it. From then on the startup pull + debounced push in
/// `CloudSyncService` keeps favorites, sports picks, channel names and
/// settings the same everywhere. This screen is the only visible part:
/// create, join, show a code, list the four device slots, show the recovery
/// code, stop, and reset.
class SyncScreen extends StatefulWidget {
  const SyncScreen({super.key});

  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen> {
  bool _loading = true;
  bool _busy = false;
  bool _linked = false;
  String? _error;
  String? _notice;
  List<SyncDeviceSlot> _devices = const [];
  SyncLink? _outgoingLink;
  String? _recoveryCode;
  // Pair-with-phone: the paste-page session this TV is waiting on, if any.
  String? _pickupId;
  DateTime? _pickupShownAt;
  Timer? _pickupTimer;
  int _pickupTick = 0;
  bool _pickupBusy = false;

  /// The slot whose name is being typed, if any. Only this device's own row
  /// offers it: every other name belongs to the device that published it.
  String? _editingSlot;

  /// What the TV shows; the server-side row TTL runs from the phone's submit.
  static const _pickupDisplay = Duration(minutes: 5);

  /// Polling runs this long past QR generation, absorbing submit skew.
  static const _pickupGrace = Duration(minutes: 6);
  late TextEditingController _joinCode;
  late TextEditingController _server;
  late TextEditingController _nameController;
  final _joinCodeFocus = FocusNode(debugLabel: 'sync-join-code');
  final _nameFocus = FocusNode(debugLabel: 'sync-device-name');
  final _serverFocus = FocusNode(debugLabel: 'sync-server');

  StorageService get _storage => context.read<StorageService>();
  CloudSyncService get _sync => context.read<CloudSyncService>();

  @override
  void initState() {
    super.initState();
    _joinCode = TextEditingController();
    _server = TextEditingController();
    _nameController = TextEditingController();
    _reload();
  }

  @override
  void dispose() {
    _stopPickupTimer();
    _joinCode.dispose();
    _server.dispose();
    _nameController.dispose();
    _joinCodeFocus.dispose();
    _nameFocus.dispose();
    _serverFocus.dispose();
    super.dispose();
  }

  void _stopPickupTimer() {
    _pickupTimer?.cancel();
    _pickupTimer = null;
    _pickupBusy = false;
  }

  void _cancelPickup() {
    _stopPickupTimer();
    if (mounted) setState(() => _pickupId = null);
  }

  /// Pair with phone instead of typing: show a paste-page QR, poll until the
  /// phone sends the digits, then run the normal join. The countdown is the
  /// display; polling runs a minute past it so a slow submit still lands.
  Future<void> _startPickup() async {
    final server = _serverText();
    if (server.isEmpty) {
      setState(() => _error = tr('Set the sync address first — it is the Worker URL from setup.'));
      return;
    }
    _stopPickupTimer();
    final id = newPickupId();
    setState(() {
      _pickupId = id;
      _pickupShownAt = DateTime.now();
      _pickupTick = 0;
      _error = null;
      _notice = null;
    });
    await _pollPickup(server, id);
    if (!mounted || _pickupId != id) return;
    _pickupTimer = Timer.periodic(const Duration(seconds: 1), (timer) async {
      final shownAt = _pickupShownAt;
      if (!mounted || _pickupId != id || shownAt == null) {
        timer.cancel();
        return;
      }
      _pickupTick += 1;
      if (DateTime.now().difference(shownAt) >= _pickupGrace) {
        _stopPickupTimer();
        if (mounted && _pickupId == id) {
          setState(() {
            _pickupId = null;
            _error = tr('That request expired or was already used. Pair with phone again for a new one.');
          });
        }
        return;
      }
      if (mounted) setState(() {});
      if (_pickupTick % 3 == 0) await _pollPickup(server, id);
    });
  }

  Future<void> _pollPickup(String server, String id) async {
    if (!mounted || _pickupId != id || _pickupBusy) return;
    _pickupBusy = true;
    try {
      final client = SyncClient(base: server);
      String? digits;
      try {
        digits = await client.fetchPickup(pickupId: id);
      } finally {
        client.close();
      }
      if (!mounted || _pickupId != id) return;
      if (digits == null) return;
      _stopPickupTimer();
      _joinCode.text = digits;
      if (mounted) setState(() => _pickupId = null);
      await _join();
    } catch (_) {
      // Transient store trouble must not kill the wait: the deadline owns the
      // end, and a late success still joins through the normal path.
    } finally {
      _pickupBusy = false;
    }
  }

  String _pickupCountdown() {
    final shownAt = _pickupShownAt;
    if (shownAt == null) return '';
    final remaining = _pickupDisplay - DateTime.now().difference(shownAt);
    if (remaining.isNegative) return tr('closing soon…');
    final s = remaining.inSeconds;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final linked = _sync.isLinked;
      _server.text = _storage.getSyncServer();
      if (linked) {
        await _refreshDevices(silent: true);
        _recoveryCode = (await _currentKeys())?.recoveryCode;
      } else {
        _devices = const [];
        _recoveryCode = null;
      }
      if (mounted) {
        setState(() {
          _linked = linked;
          _loading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is SyncException ? e.message : tr('The sync screen could not load.');
      });
    }
  }

  Future<SyncKeys?> _currentKeys() async {
    final encoded = _storage.getSyncSecret();
    if (encoded == null) return null;
    try {
      return await SyncKeys.fromSecret(base64Decode(encoded));
    } catch (_) {
      return null;
    }
  }

  String _serverText() =>
      _server.text.trim().replaceAll(RegExp(r'/+$'), '');

  Future<void> _saveServer() async {
    await _storage.setSyncServer(_serverText());
    if (mounted) {
      setState(() => _notice = tr('Sync address saved.'));
    }
  }

  /// First TV: invent the secret, remember it + the server, push what it has.
  Future<void> _create() async {
    final server = _serverText();
    if (server.isEmpty) {
      setState(() => _error = tr('Set the sync address first — it is the Worker URL from setup.'));
      return;
    }
    _stopPickupTimer();
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
      _pickupId = null;
    });
    try {
      final keys = await SyncKeys.generate();
      await _storage.setSyncSecret(base64Encode(keys.secret));
      await _storage.setSyncServer(server);
      await _storage.setSyncCursor('');
      _sync
        ..stop()
        ..start();
      await _sync.flush();
      _recoveryCode = keys.recoveryCode;
      if (!mounted) return;
      setState(() {
        _linked = true;
        _notice = tr('This TV started a new sync. On the next TV, choose Join and type the code this TV shows.');
      });
      await _refreshDevices();
    } on SyncException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = tr('The sync could not start. Check the address and try again.'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Another TV: type the 16 digits (or paste a recovery code), collect the
  /// sealed secret, verify it reads.
  Future<void> _join() async {
    final server = _serverText();
    if (server.isEmpty) {
      setState(() => _error = tr('Set the sync address first — it is the Worker URL from setup.'));
      return;
    }
    final link = await SyncLink.fromCode(_joinCode.text);
    final recoveryKeys = link == null ? await SyncKeys.fromRecoveryCode(_joinCode.text) : null;
    if (link == null && recoveryKeys == null) {
      setState(() => _error = tr('That code does not look right — 16 digits, like 1234 5678 9012 3456, or the recovery code.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    final client = SyncClient(base: server);
    try {
      SyncKeys? keys = recoveryKeys;
      if (link != null) {
        final sealed = await client.fetchLink(link);
        if (sealed == null) {
          if (mounted) {
            setState(() => _error = tr('That code is wrong, expired or already used. Ask the other TV for a new one.'));
          }
          return;
        }
        final secret = await link.open(sealed);
        keys = secret == null ? null : await SyncKeys.fromSecret(secret);
        if (keys == null) {
          if (mounted) {
            setState(() => _error = tr('That code could not be read. Ask the other TV for a new one.'));
          }
          return;
        }
      }
      if (keys == null) {
        if (mounted) {
          setState(() => _error = tr('That code could not be read. Ask the other TV for a new one.'));
        }
        return;
      }
      // The secret opens the slot; prove it reads before replacing this TV.
      // A recovery code that no sync answers means the code is wrong — never
      // start an empty household under it.
      final remote = await client.fetch(keys: keys, deviceId: 'join-check');
      if (!remote.exists) {
        if (mounted) {
          setState(() => _error = tr('No sync matches that recovery code yet. Check it, or start a new sync on this TV.'));
        }
        return;
      }
      await _storage.setSyncSecret(base64Encode(keys.secret));
      await _storage.setSyncServer(server);
      await _storage.setSyncCursor('');
      _sync
        ..stop()
        ..start();
      await _sync.syncBeforeLoad();
      _joinCode.clear();
      _recoveryCode = keys.recoveryCode;
      if (!mounted) return;
      setState(() {
        _linked = true;
        _notice = tr('This TV joined the sync. Its favorites and settings now match the household.');
      });
      await _refreshDevices();
    } on SyncException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = tr('This TV could not join. Check the address and try a new code.'));
    } finally {
      client.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Show a single-use 16-digit code for ten minutes for the next TV to type.
  Future<void> _showCode() async {
    final keys = await _currentKeys();
    final server = _storage.getSyncServer();
    if (keys == null || server.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    final client = SyncClient(base: server);
    try {
      final link = await SyncLink.create();
      await client.putLink(link, await link.seal(keys.secret));
      if (mounted) {
        setState(() {
          _outgoingLink = link;
          _notice = tr('On the other TV: Sync between TVs → Join, then type this code. It works once and expires in ten minutes.');
        });
      }
    } on SyncException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = tr('The code could not be made. Try again.'));
    } finally {
      client.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshDevices({bool silent = false}) async {
    final keys = await _currentKeys();
    final server = _storage.getSyncServer();
    final device = _storage.getSyncDevice() ?? '';
    if (keys == null || server.isEmpty) return;
    final client = SyncClient(base: server);
    try {
      final devices = await client.devices(keys: keys, deviceId: device.isEmpty ? 'sync-screen' : device);
      if (mounted) setState(() => _devices = devices);
      // A name somebody typed on another device wins over the one this device
      // reports. Adopt it here too, so a rejoin publishes the same name.
      for (final slot in devices) {
        if (slot.you && slot.name != null && slot.name != _storage.getSyncDeviceName()) {
          await _storage.setSyncDeviceName(slot.name!);
        }
      }
    } on SyncException catch (e) {
      if (!silent && mounted) setState(() => _error = e.message);
    } finally {
      client.close();
    }
  }

  Future<void> _checkNow() async {
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      await _sync.flush();
      await _refreshDevices();
      final failure = _sync.lastFailure;
      if (mounted) {
        setState(() => _notice = failure == null
            ? tr('Checked just now — this TV matches the household.')
            : tr('Checked, but: {message}', {'message': SyncException(failure).message}));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Leave the household: free this slot on the store, forget the secret here.
  Future<void> _stop() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tr('Stop syncing this TV?')),
        content: Text(tr('This TV keeps its own favorites and settings, but stops following the household. The other TVs are unchanged.')),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: Text(tr('Stop syncing'))),
        ],
      ),
    );
    if (confirmed != true) return;
    _stopPickupTimer();
    setState(() {
      _busy = true;
      _error = null;
      _pickupId = null;
    });
    try {
      final keys = await _currentKeys();
      final server = _storage.getSyncServer();
      final device = _storage.getSyncDevice() ?? '';
      if (keys != null && server.isNotEmpty && device.isNotEmpty) {
        final client = SyncClient(base: server);
        try {
          await client.forgetDevice(keys: keys, deviceId: device);
        } catch (_) {
          // Forgetting the slot is best-effort: the store frees silent
          // devices after 30 days, and this TV must unlink either way.
        } finally {
          client.close();
        }
      }
      _sync.stop();
      await _storage.setSyncSecret(null);
      await _storage.setSyncCursor('');
      _joinCode.clear();
      if (mounted) {
        setState(() {
          _linked = false;
          _devices = const [];
          _outgoingLink = null;
          _recoveryCode = null;
          _notice = tr('This TV no longer syncs. Join again any time with a code from another TV.');
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Reset for the whole household: new snapshot, every other TV must rejoin.
  Future<void> _reset() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tr('Reset sync for every TV?')),
        content: Text(tr('The household snapshot is replaced and every other TV must join again with a new code. Do this only when something is stuck.')),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: Text(tr('Reset'))),
        ],
      ),
    );
    if (confirmed != true) return;
    _stopPickupTimer();
    setState(() {
      _busy = true;
      _error = null;
      _pickupId = null;
    });
    final keys = await _currentKeys();
    final server = _storage.getSyncServer();
    final device = _storage.getSyncDevice() ?? '';
    if (keys == null || server.isEmpty) {
      setState(() {
        _busy = false;
        _error = tr('Nothing to reset — this TV is not linked.');
      });
      return;
    }
    final client = SyncClient(base: server);
    try {
      final remote = await client.fetch(keys: keys, deviceId: device.isEmpty ? 'sync-screen' : device);
      await client.reset(keys: keys, deviceId: device.isEmpty ? 'sync-screen' : device, version: remote.version);
      await _sync.flush();
      if (mounted) {
        setState(() => _notice = tr('Sync was reset. The other TVs join again with a new code from this TV.'));
      }
      await _refreshDevices();
    } on SyncException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      client.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SettingsScaffold(
      title: tr('Sync between TVs'),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (_notice != null)
          _NoticeCard(message: _notice!, kind: _NoticeKind.ok, onDone: () => setState(() => _notice = null)),
        if (_error != null)
          _NoticeCard(message: _error!, kind: _NoticeKind.error, onDone: () => setState(() => _error = null)),
        if (_loading)
          const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
        else if (!_linked) ..._unlinkedBody(context)
        else ..._linkedBody(context),
      ]),
    );
  }

  List<Widget> _unlinkedBody(BuildContext context) => [
        SettingsSection(title: tr('Keep every TV the same'), children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              tr('Favorites, sports picks, channel names and settings follow the household. No account — one TV shows a code, the others type it. Point your phone camera at the code to copy it or send it to someone near the other TV. Playlists join in at the next launch so nothing interrupts what is playing.'),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ]),
        SettingsSection(title: tr('Sync address'), children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                tr('The Worker URL from setup, the same on every TV. Households that run their own relay change only this.'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              TvTextFieldGate(
                focusNode: _serverFocus,
                builder: (context, readOnly) => TextField(
                  controller: _server,
                  focusNode: _serverFocus,
                  readOnly: readOnly,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: InputDecoration(
                    hintText: tr('https://streamsports-sync.<you>.workers.dev'),
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.check),
                      tooltip: tr('Save'),
                      onPressed: _busy ? null : _saveServer,
                    ),
                  ),
                  onSubmitted: (_) => _saveServer(),
                ),
              ),
            ]),
          ),
        ]),
        SettingsSection(title: tr('Start or join'), children: [
          TvMenuTile(
            icon: Icons.add_home_outlined,
            title: tr('Start a new sync on this TV'),
            subtitle: tr('This TV uploads what it has; the others join it'),
            trailing: _busy
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const SizedBox.shrink(),
            enabled: !_busy,
            onTap: () => _create(),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('Join with a code from another TV'), style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 4),
              Text(
                tr('Either the 16-digit code the other TV shows, or the recovery code for this household.'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              TvTextFieldGate(
                focusNode: _joinCodeFocus,
                builder: (context, readOnly) => TextField(
                  controller: _joinCode,
                  focusNode: _joinCodeFocus,
                  readOnly: readOnly,
                  keyboardType: TextInputType.text,
                  autocorrect: false,
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9A-Za-z\s\-:/#._?=&%]+'))],
                  decoration: InputDecoration(hintText: tr('1234 5678 9012 3456 or recovery code')),
                  onSubmitted: (_) => _join(),
                ),
              ),
              const SizedBox(height: 12),
              Row(children: [
                FilledButton(onPressed: _busy ? null : _join, child: Text(tr('Join'))),
              ]),
              const SizedBox(height: 8),
              TvMenuTile(
                icon: Icons.smartphone,
                title: tr('Pair with phone instead'),
                subtitle: tr('Scan with your phone, send the code here'),
                enabled: !_busy && _pickupId == null,
                onTap: () => _startPickup(),
              ),
              if (_pickupId != null)
                Container(
                  margin: const EdgeInsets.only(top: 12),
                  padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(lookTokens(context).shapeFor(12)),
                  ),
                  child: Column(children: [
                    Text(tr('Scan with the phone, then send the code'),
                        style: Theme.of(context).textTheme.bodySmall),
                    const SizedBox(height: 12),
                    Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                        child: QrImageView(
                          data: '${_serverText()}/pair/paste#$_pickupId',
                          size: 120,
                          errorCorrectionLevel: QrErrorCorrectLevel.M,
                          backgroundColor: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          tr('Waiting for the phone — {time} left', {'time': _pickupCountdown()}),
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 8),
                    TextButton(onPressed: _cancelPickup, child: Text(tr('Cancel'))),
                  ]),
                ),
            ]),
          ),
        ]),
      ];

  List<Widget> _linkedBody(BuildContext context) {
    final failure = _sync.lastFailure;
    return [
      SettingsSection(title: tr('This household'), children: [
        if (failure != null)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              tr('Last sync needed attention: {message}', {'message': SyncException(failure).message}),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error),
            ),
          ),
        TvMenuTile(
          icon: Icons.sync,
          title: tr('Check now'),
          subtitle: tr('Pull the latest, push this TV’s changes'),
          trailing: _busy
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : const SizedBox.shrink(),
          enabled: !_busy,
          onTap: () => _checkNow(),
        ),
        TvMenuTile(
          icon: Icons.qr_code_2,
          title: tr('Show a code for another TV'),
          subtitle: tr('Single use, expires in ten minutes'),
          enabled: !_busy,
          onTap: () => _showCode(),
        ),
        if (_outgoingLink != null)
          Container(
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(lookTokens(context).shapeFor(12)),
            ),
            child: Column(children: [
              Text(tr('Type on the other TV'), style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 12),
              Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                  child: QrImageView(
                    data:
                        '${_storage.getSyncServer().replaceAll(RegExp(r'/+$'), '')}/pair/copy#${_outgoingLink!.code}',
                    size: 120,
                    errorCorrectionLevel: QrErrorCorrectLevel.M,
                    backgroundColor: Colors.white,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: SelectableText(
                    _outgoingLink!.display,
                    style: Theme.of(context).textTheme.displaySmall?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                          letterSpacing: 2,
                        ),
                  ),
                ),
              ]),
              const SizedBox(height: 12),
              Text(
                tr('Phone camera reads it too — scan to open the page, copy the digits, or send them to someone near the other TV.'),
                style: Theme.of(context).textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ]),
          ),
      ]),
      SettingsSection(title: tr('Devices on this sync ({n})', {'n': _devices.length}), children: [
        if (_devices.isEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(tr('No answer from the sync service yet — Check now lists the TVs.'),
                style: Theme.of(context).textTheme.bodyMedium),
          )
        else
          for (final device in _devices)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(children: [
                Icon(device.you ? Icons.tv : Icons.tv_outlined),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    if (_editingSlot == device.slot)
                      TvTextFieldGate(
                        focusNode: _nameFocus,
                        builder: (context, readOnly) => TextField(
                          controller: _nameController,
                          focusNode: _nameFocus,
                          autofocus: true,
                          readOnly: readOnly,
                          maxLength: SyncSlotName.maxChars,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _saveName(device),
                          decoration: InputDecoration(
                            hintText: tr('Name for this device'),
                            counterText: '',
                            isDense: true,
                          ),
                        ),
                      )
                    else
                      Text(_nameOf(device)),
                    Text(
                      tr('Seen {days}', {'days': _idleText(device)}),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ]),
                ),
                if (_editingSlot == device.slot)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                      tooltip: tr('Cancel'),
                      icon: const Icon(Icons.close),
                      onPressed: _busy ? null : () => setState(() => _editingSlot = null),
                    ),
                    IconButton(
                      tooltip: tr('Save'),
                      icon: const Icon(Icons.check),
                      onPressed: _busy ? null : () => _saveName(device),
                    ),
                  ])
                else
                  IconButton(
                    tooltip: tr('Rename device'),
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: _busy ? null : () => _startRename(device),
                  )
              ]),
            ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(children: [
            TextButton(onPressed: _busy ? null : () => _refreshDevices(), child: Text(tr('Refresh list'))),
          ]),
        ),
      ]),
      if (_recoveryCode != null)
        SettingsSection(title: tr('Recovery code'), children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                tr('Write this down. It is the only way back if every TV is replaced — anyone holding it can join the sync. To pair a TV, open Join on it and type this code; scanning it opens a page that copies it with a phone.'),
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 16),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                  child: QrImageView(
                    data:
                        '${_storage.getSyncServer().replaceAll(RegExp(r'/+$'), '')}/pair/recover#$_recoveryCode',
                    size: 140,
                    errorCorrectionLevel: QrErrorCorrectLevel.M,
                    backgroundColor: Colors.white,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: SelectableText(
                    _spaced(_recoveryCode!),
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(letterSpacing: 1.5),
                  ),
                ),
              ]),
            ]),
          ),
        ]),
      SettingsSection(title: tr('Sync address'), children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: TvTextFieldGate(
            focusNode: _serverFocus,
            builder: (context, readOnly) => TextField(
              controller: _server,
              focusNode: _serverFocus,
              readOnly: readOnly,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: tr('Sync address'),
                suffixIcon: IconButton(icon: const Icon(Icons.check), tooltip: tr('Save'), onPressed: _busy ? null : _saveServer),
              ),
              onSubmitted: (_) => _saveServer(),
            ),
          ),
        ),
      ]),
      SettingsSection(title: tr('Leave or reset'), children: [
        TvMenuTile(
          icon: Icons.logout,
          title: tr('Stop syncing this TV'),
          subtitle: tr('Keeps its settings, leaves the household'),
          enabled: !_busy,
          onTap: () => _stop(),
        ),
        TvMenuTile(
          icon: Icons.warning_amber_rounded,
          title: tr('Reset sync for every TV'),
          subtitle: tr('The other TVs must join again'),
          enabled: !_busy,
          onTap: () => _reset(),
        ),
      ]),
    ];
  }

  /// What a row calls the device: its published name, else the slot. A device
  /// that never named itself still has to be tellable from the others.
  String _nameOf(SyncDeviceSlot device) {
    final name = device.name;
    if (name != null && name.isNotEmpty) return name;
    return device.you
        ? tr('This device')
        : tr('Device {slot}', {'slot': device.slot});
  }

  /// Pencil on any row: type the name here instead. Any device may name any
  /// row, and a typed name is locked, so that device cannot report over it.
  void _startRename(SyncDeviceSlot device) {
    final own = device.you ? _storage.getSyncDeviceName() : null;
    _nameController.text = device.name ?? own ?? '';
    setState(() => _editingSlot = device.slot);
  }

  /// Seal the typed name, hand it to the store, and keep a copy here when the
  /// row is this device's own, so a rejoin can publish it again.
  Future<void> _saveName(SyncDeviceSlot row) async {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() => _error = tr('Give this device a name first.'));
      return;
    }
    final keys = await _currentKeys();
    final server = _storage.getSyncServer();
    final device = _storage.getSyncDevice() ?? '';
    if (keys == null || server.isEmpty || device.isEmpty) {
      setState(() => _error = tr('Set the sync address first — it is the Worker URL from setup.'));
      return;
    }
    setState(() => _busy = true);
    final client = SyncClient(base: server);
    try {
      await client.nameDevice(keys: keys, deviceId: device, slot: row.slot, name: name);
      if (row.you) await _storage.setSyncDeviceName(name);
      if (mounted) setState(() => _editingSlot = null);
      await _refreshDevices();
    } on SyncException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      client.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  String _idleText(SyncDeviceSlot device) {
    final days = device.idleDays;
    if (days <= 0) return tr('today');
    return trPlural(days, 'yesterday · {n} day idle', '{n} days ago', {'n': days});
  }

  /// Crockford reads better in fours on a TV across the room.
  String _spaced(String code) {
    final out = StringBuffer();
    for (var i = 0; i < code.length; i += 1) {
      if (i > 0 && i % 4 == 0) out.write(' ');
      out.write(code[i]);
    }
    return out.toString();
  }
}

enum _NoticeKind { ok, error }

class _NoticeCard extends StatelessWidget {
  const _NoticeCard({required this.message, required this.kind, required this.onDone});
  final String message;
  final _NoticeKind kind;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: kind == _NoticeKind.ok
              ? Theme.of(context).colorScheme.primaryContainer
              : Theme.of(context).colorScheme.errorContainer,
          borderRadius: BorderRadius.circular(lookTokens(context).shapeFor(12)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(kind == _NoticeKind.ok ? Icons.check_circle_outline : Icons.error_outline,
                color: kind == _NoticeKind.ok
                    ? Theme.of(context).colorScheme.onPrimaryContainer
                    : Theme.of(context).colorScheme.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(child: Text(message,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: kind == _NoticeKind.ok
                        ? Theme.of(context).colorScheme.onPrimaryContainer
                        : Theme.of(context).colorScheme.onErrorContainer))),
          ]),
          const SizedBox(height: 12),
          Align(alignment: Alignment.centerRight, child: FilledButton(onPressed: onDone, child: Text(tr('Done')))),
        ]),
      );
}
