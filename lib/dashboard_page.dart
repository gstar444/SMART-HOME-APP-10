import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:provider/provider.dart';

import 'boards_page.dart';
import 'setup_page.dart';
import 'account_panel.dart';
import 'login_page.dart';
import 'secure_storage.dart';
import 'background_page.dart';
import 'cloud_settings_page.dart';
import 'dashboard_widgets.dart';
import 'device_editor.dart';
import 'device_icons.dart';
import 'home_controller.dart';
import 'models.dart';
import 'mqtt_service.dart';
import 'settings.dart';
import 'settings_page.dart';
import 'strings.dart';
import 'strings_cloud.dart';
import 'web_page.dart';
import 'wifi_page.dart';

/// Order in which control groups are shown. Unknown groups follow after these.
String _pt(SettingsController sc, String hi, String en) =>
    sc.value.hindi ? hi : en;

const List<String> _groupOrder = ['Lighting', 'Climate', 'Security', 'Scenes'];

/// Everything needed to draw one tile.
class _Tile {
  _Tile({
    required this.group,
    required this.glyph,
    required this.label,
    this.caption,
    this.active = false,
    this.outline = false,
    this.busy = false,
    this.span = 1,
    this.onTap,
    this.onLongPress,
    this.climate = false,
    this.humText,
  });

  final String group;
  final GlyphBuilder glyph;
  final String label;
  final String? caption;
  final bool active;
  final bool outline;
  final bool busy;
  final int span;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool climate;
  final String? humText;
}

GlyphBuilder _iconGlyph(IconData icon) =>
    (color, size) => Icon(icon, color: color, size: size);

GlyphBuilder _shapeGlyph(String kind) =>
    (color, size) => Glyph(kind, color: color, size: size);

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key, required this.settings, required this.esp});

  final SettingsController settings;
  final HomeController esp;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  int _room = 0;
  bool _showEnergy = true;

  SettingsController get _sc => widget.settings;
  AppSettings get _s => _sc.value;
  HomeController get _esp => widget.esp;

  // ------------------------------------------------------------- helpers
  void _snack(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  /// Tab index of a device. Rooms are stored on the boards and merged by HomeController.
  int _roomOfDevice(Esp32Device d, List<String> rooms) =>
      d.room.clamp(0, rooms.length - 1).toInt();

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsPage(controller: _sc, esp: _esp.local),
      ),
    );
  }

  void _openWifi() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WifiPage(settings: _sc, esp: _esp.local),
      ),
    );
  }

  void _openBoards() {
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const BoardsPage()));
  }

  void _openCloud() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const CloudSettingsPage()));
  }

  // ------------------------------------------------------------- actions
  Future<void> _toggle(Esp32Device d) async {
    final tr = Tr.of(_s);
    if (!_esp.online) {
      _snack(tr.errNetwork);
      return;
    }
    if (d.isLock && d.on) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr.unlockQuestion(d.name)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr.unlock),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    HapticFeedback.selectionClick();
    final error = await _esp.setDevice(d.id, !d.on);
    if (error != null) _snack(error);
  }

  Future<void> _toggleDnd(Esp32State st) async {
    if (!_esp.online) {
      _snack(Tr.of(_s).errNetwork);
      return;
    }
    HapticFeedback.selectionClick();
    final error = await _esp.setDnd(!st.dnd);
    if (error != null) _snack(error);
  }

  Future<void> _scene(String id) async {
    final tr = Tr.of(_s);
    if (!_esp.online) {
      _snack(tr.errNetwork);
      return;
    }
    HapticFeedback.selectionClick();
    final error = await _esp.runScene(id);
    _snack(error ?? tr.sceneName(id));
  }

  void _openRoutines() {
    final tr = Tr.of(_s);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  tr.routinesTitle,
                  style: Theme.of(ctx).textTheme.titleMedium,
                ),
              ),
            ),
            for (final id in const ['alloff', 'goodnight', 'dinner'])
              ListTile(
                leading: Icon(
                  id == 'alloff'
                      ? Icons.power_settings_new
                      : (id == 'goodnight' ? Icons.bedtime : Icons.restaurant),
                ),
                title: Text(tr.sceneName(id)),
                onTap: () {
                  Navigator.pop(ctx);
                  _scene(id);
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _openCamera(Esp32State st) {
    final tr = Tr.of(_s);
    if (st.camera.isEmpty) {
      _snack(tr.cameraNotSet);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SimpleWebScreen(title: tr.securityCam, url: st.camera),
      ),
    );
  }

  // ------------------------------------------------- add / edit / remove
  Future<void> _addDevice({String? icon}) async {
    final tr = Tr.of(_s);
    final st = _esp
        .local
        .state; // pins and limits come from the board that will be wired
    if (st == null || !_esp.localOnline) {
      _snack(tr.localOnly);
      return;
    }
    if (st.devices.length >= st.maxDevices) {
      _snack(tr.ctlLimit(st.maxDevices));
      return;
    }
    final draft = await showDeviceEditor(
      context,
      tr: tr,
      state: st,
      rooms: _esp.roomNames,
      room: _room,
      presetIcon: icon,
    );
    if (draft == null || !mounted) return;
    final error = await _esp.addDevice(
      name: draft.name,
      icon: draft.icon,
      pin: draft.pin,
      room: draft.room,
      watts: draft.watts,
    );
    _snack(error ?? tr.ctlAdded);
  }

  /// Moves a button up (-1) or down (1) inside its own room, by swapping its order with the neighbour.

  /// Chooses the section (group) a button is shown in. Kept in the app only.
  Future<void> _changeSection(Esp32Device d) async {
    final sections = <String>{
      for (final x in _esp.state?.devices ?? const <Esp32Device>[])
        _sc.value.groupOf[x.id] ?? x.group,
    }.toList()..sort();
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('सेक्शन चुनें'),
        children: [
          for (final g in sections)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, g),
              child: Text(g),
            ),
        ],
      ),
    );
    if (picked == null) return;
    final map = Map<String, String>.from(_sc.value.groupOf)..[d.id] = picked;
    await _sc.update(_sc.value.copyWith(groupOf: map));
    if (mounted) setState(() {});
  }

  Future<void> _editControl(Esp32Device d) async {
    final tr = Tr.of(_s);
    final st = _esp.local.state;
    final mine = _esp.localDevice(
      d,
    ); // the local copy knows the GPIO pin; the cloud copy does not
    if (st == null || mine == null || !_esp.localOnline) {
      _snack(tr.localOnly);
      return;
    }
    final draft = await showDeviceEditor(
      context,
      tr: tr,
      state: st,
      rooms: _esp.roomNames,
      room: _roomOfDevice(d, _esp.roomNames),
      editing: mine,
    );
    if (draft == null || !mounted) return;
    final error = await _esp.updateDevice(
      d.id,
      name: draft.name,
      icon: draft.icon,
      pin: draft.pin,
      room: draft.room,
      watts: draft.watts,
    );
    _snack(error ?? tr.ctlSaved);
  }

  Future<void> _deleteControl(Esp32Device d) async {
    final tr = Tr.of(_s);
    if (!_esp.localOnline) {
      _snack(tr.localOnly);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr.ctlDeleteQ(d.name)),
        content: Text(tr.ctlDeleteHelp),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr.delete),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final error = await _esp.deleteDevice(d.id);
    _snack(error ?? tr.ctlDeleted);
  }

  /// Long-press on a tile: edit (name, icon, GPIO), move room or remove.
  void _deviceMenu(Esp32Device d) {
    final tr = Tr.of(_s);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: Text(tr.ctlMenuEdit),
              onTap: () {
                Navigator.pop(ctx);
                _editControl(d);
              },
            ),
            ListTile(
              leading: const Icon(Icons.view_list_outlined),
              title: const Text('सेक्शन बदलें'),
              onTap: () {
                Navigator.pop(ctx);
                _changeSection(d);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(tr.ctlMenuDelete),
              onTap: () {
                Navigator.pop(ctx);
                _deleteControl(d);
              },
            ),
          ],
        ),
      ),
    );
  }

  // --------------------------------------------------------------- rooms
  Future<String?> _askName(String title, String initial) {
    final tr = Tr.of(_s);
    final field = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: field,
          autofocus: true,
          decoration: InputDecoration(
            labelText: tr.roomName,
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, field.text),
            child: Text(tr.save),
          ),
        ],
      ),
    );
  }

  Future<void> _addRoom() async {
    final tr = Tr.of(_s);
    final name = await _askName(
      tr.addRoom,
      'Room ${_esp.roomNames.length + 1}',
    );
    if (name == null || name.trim().isEmpty) return;
    final error = await _esp.addRoom(name);
    if (error != null) {
      _snack(error);
      return;
    }
    // the new tab appears when the boards report it; jump to it as soon as it does
    if (mounted) setState(() => _room = _esp.roomNames.length);
  }

  Future<void> _renameRoom(int index) async {
    final tr = Tr.of(_s);
    final name = await _askName(tr.renameRoom, _esp.roomNames[index]);
    if (name == null || name.trim().isEmpty) return;
    final error = await _esp.renameRoom(index, name);
    if (error != null) _snack(error);
  }

  Future<void> _deleteRoom(int index) async {
    final tr = Tr.of(_s);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr.deleteRoom),
        content: Text(_esp.roomNames[index]),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr.delete),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final error = await _esp.deleteRoom(index);
    if (error != null) {
      _snack(error);
      return;
    }
    if (mounted) {
      setState(
        () => _room = math.max(0, math.min(_room, _esp.roomNames.length - 2)),
      );
    }
  }

  void _roomMenu(int index) {
    final tr = Tr.of(_s);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: Text(tr.renameRoom),
              onTap: () {
                Navigator.pop(ctx);
                _renameRoom(index);
              },
            ),
            if (_esp.roomNames.length > 1)
              ListTile(
                leading: const Icon(Icons.delete_outline),
                title: Text(tr.deleteRoom),
                onTap: () {
                  Navigator.pop(ctx);
                  _deleteRoom(index);
                },
              ),
          ],
        ),
      ),
    );
  }

  // --------------------------------------------------------------- tiles
  static const Set<String> _lightingIcons = {'light', 'fan', 'plug'};

  List<_Tile> _buildTiles(Tr tr, Esp32State st, int room) {
    final tiles = <_Tile>[];

    for (final d
        in ([...st.devices]..sort(
          (a, b) => (_sc.value.order[a.id] ?? 0).compareTo(
            _sc.value.order[b.id] ?? 0,
          ),
        ))) {
      if (_roomOfDevice(d, _esp.roomNames) != room) continue;
      String caption;
      if (d.isLock) {
        caption = d.on ? tr.capLocked : tr.capUnlocked;
      } else if (d.type == 'pir') {
        caption = d.on ? tr.capMotion : tr.capClear;
      } else {
        caption = d.on ? tr.capOn : tr.capOff;
      }
      if (!d.available) caption = tr.capOffline;
      tiles.add(
        _Tile(
          group: _lightingIcons.contains(d.icon)
              ? 'Lighting'
              : (_sc.value.groupOf[d.id] ?? d.group),
          glyph: glyphFor(d.icon, d.on),
          label: d.name,
          caption: caption,
          active: d.on,
          outline: d.icon == 'heater',
          span: d.isLock ? 2 : 1,
          busy: false,
          onTap: d.controllable ? () => _toggle(d) : null,
          onLongPress: () => _deviceMenu(d),
        ),
      );
    }

    // House-level tiles are shown in every room.
    final temp = st.temp;
    final hum = st.hum;
    tiles.add(
      _Tile(
        group: 'Climate',
        glyph: _iconGlyph(Icons.device_thermostat),
        label: tr.tempSensor,
        caption: temp == null ? '—' : '${temp.toStringAsFixed(1)}°C',
        climate: true,
        humText: hum == null ? '—' : tr.humidityText(hum.round()),
      ),
    );
    tiles.add(
      _Tile(
        group: 'Climate',
        glyph: _iconGlyph(Icons.videocam),
        label: tr.securityCam,
        caption: st.camera.isEmpty ? '—' : tr.capView,
        onTap: () => _openCamera(st),
      ),
    );
    tiles.add(
      _Tile(
        group: 'Scenes',
        glyph: _iconGlyph(Icons.bedtime),
        label: tr.dnd,
        caption: st.dnd ? tr.capOn : tr.capOff,
        active: st.dnd,
        busy: false,
        onTap: () => _toggleDnd(st),
      ),
    );
    tiles.add(
      _Tile(
        group: 'Scenes',
        glyph: _iconGlyph(Icons.manage_history),
        label: tr.routines,
        onTap: _openRoutines,
      ),
    );
    tiles.add(
      _Tile(
        group: 'Scenes',
        glyph: _shapeGlyph('candle'),
        label: tr.moodDinner,
        caption: tr.capRun,
        busy: false,
        onTap: () => _scene('dinner'),
      ),
    );
    return tiles;
  }

  Widget _tileGrid(
    List<_Tile> tiles,
    double tileWidth,
    Color accent,
    bool dim,
    bool wide,
    double usable,
  ) {
    final tr = Tr.of(_s);
    final groups = <String>[
      ..._groupOrder.where((g) => tiles.any((t) => t.group == g)),
      ...tiles
          .map((t) => t.group)
          .where((g) => !_groupOrder.contains(g))
          .toSet(),
    ];
    final boxes = <Widget>[];
    for (final g in groups) {
      final items = <_Tile>[...tiles.where((t) => t.group == g)];
      if (g == 'Climate') {
        final climate = items.where((t) => t.climate).toList();
        final camera = items.where((t) => !t.climate).toList();
        final half = (usable - 14) / 2;
        boxes.add(
          SizedBox(
            width: usable,
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  GroupBox(
                    title: tr.climateTempTitle,
                    width: half,
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      children: [
                        for (final t in climate)
                          ClimateTile(
                            width: half - 26,
                            label: t.label,
                            tempText: t.caption ?? '—',
                            humText: t.humText ?? '—',
                            accent: accent,
                            dim: dim,
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 14),
                  GroupBox(
                    title: tr.climateSecurityTitle,
                    width: half,
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      children: [
                        for (final t in camera)
                          DeviceTile(
                            width: tileWidth,
                            glyph: t.glyph,
                            label: t.label,
                            caption: t.caption,
                            accent: accent,
                            active: t.active,
                            outline: t.outline,
                            busy: t.busy,
                            span: t.span,
                            dim: dim,
                            onTap: t.onTap,
                            onLongPress: t.onLongPress,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        continue;
      }
      final cells = items.fold<int>(0, (sum, t) => sum + t.span);
      final boxWidth = wide
          ? math.min(usable, cells * tileWidth + (cells - 1) * 12 + 26)
          : usable;
      boxes.add(
        GroupBox(
          title: tr.group(g),
          width: boxWidth,
          child: Wrap(
            spacing: 12,
            runSpacing: 16,
            alignment: WrapAlignment.center,
            children: [
              for (final t in items)
                if (t.climate)
                  ClimateTile(
                    width: tileWidth,
                    label: t.label,
                    tempText: t.caption ?? '—',
                    humText: t.humText ?? '—',
                    accent: accent,
                    dim: dim,
                  )
                else
                  DeviceTile(
                    width: tileWidth,
                    glyph: t.glyph,
                    label: t.label,
                    caption: t.caption,
                    accent: accent,
                    active: t.active,
                    outline: t.outline,
                    busy: t.busy,
                    span: t.span,
                    dim: dim && t.group != 'Scenes',
                    onTap: t.onTap,
                    onLongPress: t.onLongPress,
                  ),
            ],
          ),
        ),
      );
    }
    return Wrap(spacing: 14, runSpacing: 16, children: boxes);
  }

  // ------------------------------------------------------------- sections
  void _openAccount() {
    final user = FirebaseAuth.instance.currentUser;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (user != null) ...[
              AccountHeader(user: user),
              ListTile(
                leading: const Icon(Icons.badge_outlined),
                title: Text(_pt(_sc, 'यूज़रनेम बदलें', 'Change username')),
                subtitle: const Text('नया यूज़रनेम चुनें, पुराना तुरंत बंद'),
                onTap: () {
                  Navigator.pop(ctx);
                  startUsernameChange(context, user);
                },
              ),
            ],
            const Divider(),
            ListTile(
              leading: const Icon(Icons.cloud_outlined),
              title: Text(_pt(_sc, 'MQTT सेटिंग', 'MQTT settings')),
              subtitle: Text(
                _pt(
                  _sc,
                  'एक बार भरें, अपने आप सेव रहेगी',
                  'Set once, saved automatically',
                ),
              ),
              onTap: () {
                Navigator.pop(ctx);
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => SetupPage(
                      store: context.read<SecureStore>(),
                      settings: _sc,
                    ),
                  ),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.logout),
              title: Text(_pt(_sc, 'लॉग आउट', 'Log out')),
              onTap: () async {
                Navigator.pop(ctx);
                final nav = Navigator.of(context, rootNavigator: true);
                await FirebaseAuth.instance.signOut();
                nav.pushAndRemoveUntil(
                  MaterialPageRoute<void>(
                    builder: (_) => LoginPage(settings: _sc),
                  ),
                  (_) => false,
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _topBar(Tr tr) {
    final s = _s;
    return Row(
      children: [
        GestureDetector(
          onTap: _openAccount,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.asset(
              'assets/images/app_logo.png',
              width: 30,
              height: 30,
              cacheWidth: 90,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            s.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 0.5),
          ),
        ),
        if (s.devices.length > 1)
          PopupMenuButton<int>(
            tooltip: tr.switchDevice,
            icon: Icon(
              Icons.devices_other_outlined,
              color: Theme.of(context).colorScheme.onSurface,
            ),
            onSelected: (i) => _sc.update(s.copyWith(activeDevice: i)),
            itemBuilder: (_) => [
              for (var i = 0; i < s.devices.length; i++)
                CheckedPopupMenuItem<int>(
                  value: i,
                  checked: i == s.activeDevice,
                  child: Text(s.devices[i].name),
                ),
            ],
          ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: tr.refresh,
          icon: Icon(
            Icons.refresh,
            color: Theme.of(context).colorScheme.onSurface,
          ),
          onPressed: _esp.refresh,
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: tr.wifiSettings,
          icon: Icon(
            _esp.online ? Icons.wifi : Icons.wifi_off,
            color: Theme.of(context).colorScheme.onSurface,
          ),
          onPressed: _openWifi,
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: tr.cloudIconTip,
          icon: Icon(switch (_esp.mqtt.phase) {
            MqttPhase.connected => Icons.cloud_done_outlined,
            MqttPhase.connecting ||
            MqttPhase.reconnecting => Icons.cloud_sync_outlined,
            MqttPhase.failed => Icons.cloud_off_outlined,
            MqttPhase.disabled => Icons.cloud_outlined,
          }),
          onPressed: _openCloud,
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: tr.settings,
          icon: Icon(
            Icons.tune,
            color: Theme.of(context).colorScheme.onSurface,
          ),
          onPressed: _openSettings,
        ),
      ],
    );
  }

  Widget _header(Tr tr, Esp32State? st, Color accent, bool dark, bool wide) {
    final online = _esp.online;
    final ssid = (st == null || st.ssid.isEmpty) ? '—' : st.ssid;
    final signal = (st == null || !online) ? '—' : '${st.rssi} dBm';
    final toggle = ThemeToggle(
      dark: dark,
      onChanged: (_) => _sc.update(
        _s.copyWith(themeMode: dark ? ThemeMode.light : ThemeMode.dark),
      ),
    );
    final clock = ClockCard(tr: tr, glow: accent, ssid: ssid);
    final infoRow = Row(
      children: [
        Expanded(
          child: _InfoTile(
            icon: Icons.circle,
            iconColor: online
                ? const Color(0xFF22C55E)
                : const Color(0xFFEF4444),
            label: tr.statusLabel,
            value: online ? tr.online : tr.offline,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _InfoTile(
            icon: Icons.signal_cellular_alt,
            label: tr.signalLabel,
            value: signal,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _InfoTile(
            icon: Icons.wifi,
            label: tr.wifiLabel,
            value: ssid,
            onTap: _openWifi,
          ),
        ),
      ],
    );
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: clock),
            const SizedBox(width: 10),
            toggle,
          ],
        ),
        const SizedBox(height: 12),
        infoRow,
      ],
    );
  }

  Widget _roomBar(Tr tr, Color accent, int room) {
    final rooms = _esp.roomNames;
    final muted = Theme.of(context).colorScheme.onSurface
        .withValues(alpha: 0.62);
    return Row(
      children: [
        GestureDetector(
          onTap: () => setState(() => _showEnergy = !_showEnergy),
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: Glyph(
              'floorplan',
              color: _showEnergy ? accent : muted,
              size: 34,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < rooms.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: RoomChip(
                      label: rooms[i],
                      selected: i == room,
                      accent: accent,
                      onTap: () => setState(() => _room = i),
                      onLongPress: () => _roomMenu(i),
                    ),
                  ),
              ],
            ),
          ),
        ),
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _addRoom,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.add, size: 24, color: muted),
                Text(
                  tr.addRoom,
                  style: TextStyle(fontSize: 10.5, color: muted),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// "Add Bulb", "Add Fan" and "Add Device" shortcuts.
  Widget _addBar(Tr tr) {
    return Align(
      alignment: Alignment.center,
      child: FilledButton.icon(
        onPressed: () => _addDevice(),
        icon: const Icon(Icons.add),
        label: Text(tr.addAnyDevice),
      ),
    );
  }

  Widget _energy(Tr tr, Esp32State st, int room, Color accent) {
    final ids = <String>{};
    var watts = 0.0;
    var wh = 0.0;
    for (final d in st.devices) {
      if (!d.isSwitch || _roomOfDevice(d, _esp.roomNames) != room) continue;
      ids.add(d.id);
      if (d.on) watts += d.watts;
      wh += d.wh;
    }
    final series = <double>[
      for (final sample in _esp.samples)
        ids.fold<double>(0, (sum, id) => sum + (sample[id] ?? 0)),
    ];
    return EnergyCard(
      tr: tr,
      room: _esp.roomNames[room],
      kwh: wh / 1000,
      watts: watts,
      series: series,
      accent: accent,
    );
  }

  Widget _authBanner(Tr tr) {
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      child: Row(
        children: [
          const Icon(Icons.key_off, color: Color(0xFFEF4444)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _esp.error ?? tr.errAuth,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }

  Widget _offlineBanner(Tr tr) {
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      child: Row(
        children: [
          const Icon(Icons.wifi_off, color: Color(0xFFEF4444)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _esp.error ?? tr.errNetwork,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          TextButton(onPressed: _esp.refresh, child: Text(tr.retry)),
        ],
      ),
    );
  }

  Widget _emptyOffline(Tr tr) {
    return GlassCard(
      padding: const EdgeInsets.all(22),
      child: Column(
        children: [
          const Icon(
            Icons.wifi_off_rounded,
            size: 48,
            color: Color(0xFFEF4444),
          ),
          const SizedBox(height: 12),
          Text(
            tr.cantReach,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 6),
          Text(
            _esp.error ?? tr.cantReachHelp,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: _esp.refresh,
                icon: const Icon(Icons.refresh),
                label: Text(tr.retry),
              ),
              OutlinedButton.icon(
                onPressed: _openWifi,
                icon: const Icon(Icons.wifi),
                label: Text(tr.wifiSettings),
              ),
              OutlinedButton.icon(
                onPressed: _openSettings,
                icon: const Icon(Icons.tune),
                label: Text(tr.openSettings),
              ),
              OutlinedButton.icon(
                onPressed: _openBoards,
                icon: const Icon(Icons.developer_board),
                label: Text(tr.boardsTitle),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _splash(Tr tr) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: Image.asset(
              'assets/images/app_logo.png',
              width: 112,
              height: 112,
              cacheWidth: 336,
            ),
          ),
          const SizedBox(height: 22),
          const SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(strokeWidth: 2.6),
          ),
          const SizedBox(height: 14),
          Text(tr.connecting),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- build
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_sc, _esp]),
      builder: (context, _) {
        final s = _s;
        final tr = Tr.of(s);
        final st = _esp.state;
        final accent = Color(s.accent);
        final dark = Theme.of(context).brightness == Brightness.dark;
        final room = _room.clamp(0, _esp.roomNames.length - 1).toInt();

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
          child: Scaffold(
            body: _Backdrop(
              dark: dark,
              accent: accent,
              child: SafeArea(
                child: !_esp.loaded
                    ? _splash(tr)
                    : LayoutBuilder(
                        builder: (context, c) {
                          final width = math.min(c.maxWidth, 1000.0);
                          final usable = width - 32;
                          final wide = c.maxWidth >= 720;
                          final inner = usable - 26; // inside a group box
                          final cols = (inner / 76).floor().clamp(3, 6).toInt();
                          final tileWidth = wide
                              ? 96.0
                              : (inner - (cols - 1) * 12) / cols;
                          return RefreshIndicator(
                            onRefresh: _esp.refresh,
                            child: Align(
                              alignment: Alignment.topCenter,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 1000,
                                ),
                                child: ListView(
                                  physics:
                                      const AlwaysScrollableScrollPhysics(),
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    8,
                                    16,
                                    28,
                                  ),
                                  children: [
                                    _topBar(tr),
                                    const SizedBox(height: 8),
                                    _header(tr, st, accent, dark, wide),
                                    const SizedBox(height: 16),
                                    if (st == null)
                                      _emptyOffline(tr)
                                    else ...[
                                      if (!_esp.online) ...[
                                        _offlineBanner(tr),
                                        const SizedBox(height: 14),
                                      ],
                                      if (_esp.isAuthError) ...[
                                        _authBanner(tr),
                                        const SizedBox(height: 14),
                                      ],
                                      _roomBar(tr, accent, room),
                                      const SizedBox(height: 10),
                                      if (_showEnergy) ...[
                                        _energy(tr, st, room, accent),
                                        const SizedBox(height: 18),
                                      ],
                                      _tileGrid(
                                        _buildTiles(tr, st, room),
                                        tileWidth,
                                        accent,
                                        !_esp.online,
                                        wide,
                                        usable,
                                      ),
                                      const SizedBox(height: 18),
                                      _addBar(tr),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Backdrop extends StatefulWidget {
  const _Backdrop({
    required this.dark,
    required this.accent,
    required this.child,
  });

  final bool dark;
  final Color accent;
  final Widget child;

  @override
  State<_Backdrop> createState() => _BackdropState();
}

class _BackdropState extends State<_Backdrop> {
  HomeBackground? _bg;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final bg = await HomeBackground.load();
    if (!mounted) return;
    setState(() => _bg = bg);
  }

  @override
  void didUpdateWidget(covariant _Backdrop old) {
    super.didUpdateWidget(old);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final bg = _bg;
    final photo = bg?.photoPath;
    return Stack(
      children: [
        Positioned.fill(
          child: photo != null
              ? Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.file(File(photo), fit: BoxFit.cover),
                    ColoredBox(color: Colors.black.withValues(alpha: bg!.dim)),
                  ],
                )
              : PresetBg(preset: bg?.preset ?? BgPreset.aurora),
        ),
        widget.child,
      ],
    );
  }
}

class _InfoTile extends StatelessWidget {
  const _InfoTile({
    required this.icon,
    required this.label,
    required this.value,
    this.iconColor,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color? iconColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurface
        .withValues(alpha: 0.62);
    return GlassCard(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: iconColor ?? muted),
          const SizedBox(height: 6),
          Text(label, style: TextStyle(fontSize: 11, color: muted)),
          const SizedBox(height: 3),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}
