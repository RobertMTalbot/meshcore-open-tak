// MeshCore Open TAK: composing an MECP message (lib/mecp/) by hand, from the
// "+" menu of a channel or DM.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:mecp/mecp.dart' as mecp;
import 'package:provider/provider.dart';

import '../l10n/l10n.dart';
import '../mecp/mecp_codebook.dart';
import '../mecp/mecp_compose.dart';
import '../team/team_service.dart';
import '../theme/mesh_theme.dart';
import '../utils/radio_guard.dart';
import '../widgets/adaptive_app_bar_title.dart';
import '../widgets/chat_send_pipeline.dart';
import '../widgets/mecp_card.dart';
import '../widgets/mesh_ui.dart';

/// Opens the MECP form for a chat. [send] gets the finished line, at most
/// [maxBytes] long (and never over MECP's own 200), under the chat's [guard].
Future<void> showMecpCompose(
  BuildContext context, {
  required String recipient,
  required int maxBytes,
  required ChatSendGuard guard,
  required Future<void> Function(String line) send,
}) {
  final team = context.read<TeamService>();
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => MecpComposeScreen(
        recipient: recipient,
        maxBytes: math.min(maxBytes, 200),
        callsign: team.callsign,
        fix: () => team.fix,
        phoneFix: _freshPhoneFix,
        guard: guard,
        send: send,
      ),
    ),
  );
}

/// Where the phone is right now, asking for the permission if needed, or null
/// if it can't tell (location off, refused, no fix in time, no GPS support).
Future<TeamFix?> _freshPhoneFix() async {
  try {
    if (!await Geolocator.isLocationServiceEnabled()) return null;
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.deniedForever) {
      return null;
    }
    final p = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        timeLimit: Duration(seconds: 15),
      ),
    );
    return TeamFix(
      lat: p.latitude,
      lon: p.longitude,
      accuracy: p.accuracy,
      time: p.timestamp,
      source: TeamFixSource.phone,
    );
  } catch (_) {
    return null;
  }
}

class MecpComposeScreen extends StatefulWidget {
  final String recipient;
  final int maxBytes;

  /// Filled in to start with.
  final String callsign;

  /// The best position already known, or null. The radio's own may be old.
  final TeamFix? Function() fix;

  /// Asks the phone's GPS for a new fix; null if it has none.
  final Future<TeamFix?> Function() phoneFix;
  final ChatSendGuard guard;
  final Future<void> Function(String line) send;

  const MecpComposeScreen({
    super.key,
    required this.recipient,
    required this.maxBytes,
    required this.callsign,
    required this.fix,
    required this.phoneFix,
    required this.guard,
    required this.send,
  });

  @override
  State<MecpComposeScreen> createState() => _MecpComposeScreenState();
}

class _MecpComposeScreenState extends State<MecpComposeScreen> {
  /// B01 says an automatic beacon is running, which this page doesn't do.
  static const _notOffered = {'B01'};

  int? _severity;
  final Set<String> _codes = {};
  TeamFix? _position;

  /// Waiting for the phone's GPS.
  bool _locating = false;

  /// Position was switched on, but nothing knows it.
  bool _noPosition = false;

  /// Counts the switch's changes, so a late fix can't undo a newer one.
  int _positionRequest = 0;
  final _search = TextEditingController();
  final _people = TextEditingController();
  final _eta = TextEditingController();
  late final _callsign = TextEditingController(
    text: mecpCallsign(widget.callsign) ?? '',
  );
  final _reference = TextEditingController();
  final _note = TextEditingController();

  @override
  void dispose() {
    for (final c in [_search, _people, _eta, _callsign, _reference, _note]) {
      c.dispose();
    }
    super.dispose();
  }

  void _changed(String _) => setState(() {});

  void _setCode(String code, bool on) =>
      setState(() => on ? _codes.add(code) : _codes.remove(code));

  bool get _positionIsRadio => _position?.source == TeamFixSource.radio;

  /// On: the phone's position if it can be had, else the radio's (marked as
  /// such). Send waits meanwhile; switching off again ends the wait.
  Future<void> _setPosition(bool on) async {
    final request = ++_positionRequest;
    final known = on ? widget.fix() : null;
    final needsGps =
        on && (known == null || known.source == TeamFixSource.radio);
    setState(() {
      _position = needsGps ? null : known;
      _locating = needsGps;
      _noPosition = false;
    });
    if (!needsGps) return;
    final phone = await widget.phoneFix();
    if (!mounted || request != _positionRequest) return;
    setState(() {
      _position = phone ?? widget.fix();
      _locating = false;
      _noPosition = _position == null;
    });
  }

  bool get _referenceOk =>
      _reference.text.trim().isEmpty || mecpReference(_reference.text) != null;

  /// Null until a severity and a code are picked, over MECP's 200 bytes, or
  /// for a position out of range.
  String? get _line {
    final severity = _severity;
    if (severity == null) return null;
    try {
      return mecpLine(
        severity: severity,
        codes: _codes,
        lat: _position?.lat,
        lon: _position?.lon,
        callsign: _callsign.text,
        reference: _reference.text,
        pax: int.tryParse(_people.text),
        etaMinutes: int.tryParse(_eta.text),
        note: _note.text,
      );
    } on mecp.EncodeException {
      return null;
    }
  }

  Future<void> _send(String line, mecp.Message message) async {
    // Not isDrill: apps that don't know D02 as a test sound a real alarm.
    if (message.severity == 0 && !message.codes.contains('D01')) {
      final confirmed = await _confirmMayday(message);
      if (!confirmed || !mounted) return;
    }
    // Refused: the form stays, with everything in it.
    if (widget.guard.isBusy ||
        !ensureRadioConnected(context) ||
        !widget.guard.checkCooldown(context)) {
      return;
    }
    dispatchChatSend(widget.send(line), logTag: 'MECP');
    widget.guard.markDispatched();
    Navigator.of(context).pop();
  }

  Future<bool> _confirmMayday(mecp.Message message) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final l10n = dialogContext.l10n;
        final scheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          title: Text(l10n.mecp_composeConfirmTitle),
          content: Text(
            [
              l10n.mecp_composeConfirmBody(widget.recipient),
              if (message.gps == null)
                l10n.mecp_composeConfirmNoPosition
              else if (_positionIsRadio)
                l10n.mecp_composeConfirmRadioPosition,
            ].join('\n\n'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(l10n.common_cancel),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: scheme.error,
                foregroundColor: scheme.onError,
              ),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(l10n.mecp_composeSend),
            ),
          ],
        );
      },
    );
    return confirmed ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final locale = Localizations.localeOf(context);
    final pack = MecpCodebook.packFor(
      locale.languageCode,
      locale.scriptCode ?? locale.countryCode,
    );
    final ready = MecpCodebook.cached(pack);
    return Scaffold(
      appBar: AppBar(
        title: AdaptiveAppBarTitle(context.l10n.mecp_composeTitle),
        centerTitle: true,
      ),
      body: SafeArea(
        child: ready != null
            ? _body(context, ready)
            : FutureBuilder<MecpCodebook>(
                future: MecpCodebook.load(pack),
                builder: (context, snap) => snap.hasData
                    ? _body(context, snap.data!)
                    : const Center(child: CircularProgressIndicator()),
              ),
      ),
    );
  }

  Widget _body(BuildContext context, MecpCodebook book) {
    final l10n = context.l10n;
    final line = _line;
    final message = line == null ? null : mecp.Message.tryParse(line);
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(top: 8, bottom: 16),
            children: [
              MeshInfoCard(l10n.mecp_composeIntro(widget.recipient)),
              SectionHeader(l10n.mecp_composeSeverity),
              _severityPicker(book),
              SectionHeader(l10n.mecp_composeCodes),
              ..._codePicker(context, book),
              SectionHeader(l10n.mecp_composeDetails),
              ..._details(context),
              SectionHeader(l10n.mecp_composePreview),
              MeshCard(
                child: message == null
                    ? Text(l10n.mecp_composeIncomplete)
                    : MecpCard(
                        message: message,
                        textColor: Theme.of(context).colorScheme.onSurface,
                        fontSize: 15,
                      ),
              ),
            ],
          ),
        ),
        _sendBar(context, line, message),
      ],
    );
  }

  Widget _severityPicker(MecpCodebook book) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final s in const [0, 1, 2, 3])
          ChoiceChip(
            label: Text(book.severityName(s)),
            selected: _severity == s,
            selectedColor: mecpSeverityColors(s).$1,
            checkmarkColor: mecpSeverityColors(s).$2,
            labelStyle: _severity == s
                ? TextStyle(color: mecpSeverityColors(s).$2)
                : null,
            onSelected: (_) => setState(() => _severity = s),
          ),
      ],
    ),
  );

  List<Widget> _codePicker(BuildContext context, MecpCodebook book) {
    final l10n = context.l10n;
    final query = _search.text.trim().toLowerCase();
    List<String> codesIn(String letter) => [
      for (final c in book.codesIn(letter))
        if (!_notOffered.contains(c)) c,
    ];
    final matches = query.isEmpty
        ? const <String>[]
        : [
            for (final (letter, _) in book.categories)
              for (final c in codesIn(letter))
                if (c.toLowerCase().contains(query) ||
                    (book.meaning(c) ?? '').toLowerCase().contains(query))
                  c,
          ];
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: TextField(
          controller: _search,
          onChanged: _changed,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            labelText: l10n.mecp_composeSearch,
            prefixIcon: const Icon(Icons.search),
            suffixIcon: query.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: l10n.common_clearSearch,
                    onPressed: () => setState(_search.clear),
                  ),
          ),
        ),
      ),
      MeshCard(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (query.isEmpty)
              for (final (letter, name) in book.categories)
                _category(name, letter, codesIn(letter), book)
            else if (matches.isEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(l10n.mecp_composeNoMatch),
              )
            else
              for (final c in matches) _codeRow(c, book),
          ],
        ),
      ),
    ];
  }

  Widget _category(
    String name,
    String letter,
    List<String> codes,
    MecpCodebook book,
  ) {
    final picked = codes.where(_codes.contains).join(' ');
    return ExpansionTile(
      key: PageStorageKey('mecp-category-$letter'),
      shape: const Border(),
      collapsedShape: const Border(),
      title: Text(name),
      subtitle: picked.isEmpty ? null : Text(picked, style: MeshTheme.mono()),
      children: [for (final c in codes) _codeRow(c, book)],
    );
  }

  Widget _codeRow(String code, MecpCodebook book) => CheckboxListTile(
    key: ValueKey('mecp-code-$code'),
    controlAffinity: ListTileControlAffinity.leading,
    dense: true,
    title: Text(book.meaning(code) ?? code),
    secondary: Text(code, style: MeshTheme.mono()),
    value: _codes.contains(code),
    onChanged: (on) => _setCode(code, on ?? false),
  );

  List<Widget> _details(BuildContext context) {
    final l10n = context.l10n;
    final fix = _position;
    final String where;
    if (_locating) {
      where = l10n.mecp_composeLocating;
    } else if (fix != null) {
      final at = [
        '${fix.lat.toStringAsFixed(5)}, ${fix.lon.toStringAsFixed(5)}',
        if (fix.accuracy > 0) '±${fix.accuracy.ceil()} m',
      ].join(' ');
      where = _positionIsRadio
          ? l10n.mecp_composePositionRadio(at)
          : l10n.mecp_composePositionGps(at);
    } else {
      where = _noPosition
          ? l10n.mecp_composeNoPosition
          : l10n.mecp_composePositionOff;
    }
    return [
      SwitchListTile(
        title: Text(l10n.mecp_composeDrill),
        subtitle: Text(l10n.mecp_composeDrillHelp),
        value: _codes.contains('D01'),
        onChanged: (on) => _setCode('D01', on),
      ),
      SwitchListTile(
        title: Text(l10n.mecp_composePosition),
        subtitle: Text(
          where,
          style: _positionIsRadio || _noPosition
              ? TextStyle(color: Theme.of(context).colorScheme.error)
              : null,
        ),
        value: _position != null || _locating,
        onChanged: (on) => unawaited(_setPosition(on)),
      ),
      _field(_people, l10n.mecp_composePeople, digits: true),
      if (_codes.contains('R03'))
        _field(_eta, l10n.mecp_composeEta, digits: true),
      _field(_callsign, l10n.mecp_composeCallsign),
      _field(
        _reference,
        l10n.mecp_composeReference,
        error: _referenceOk ? null : l10n.mecp_composeReferenceError,
      ),
      _field(_note, l10n.mecp_composeNote, maxLines: 4),
    ];
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    bool digits = false,
    int maxLines = 1,
    String? error,
  }) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
    child: TextField(
      controller: controller,
      onChanged: _changed,
      minLines: 1,
      maxLines: maxLines,
      keyboardType: digits ? TextInputType.number : null,
      inputFormatters: digits
          ? [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(5),
            ]
          : null,
      decoration: InputDecoration(labelText: label, errorText: error),
    ),
  );

  /// The line as it goes out, its size, and Send: always in view.
  Widget _sendBar(BuildContext context, String? line, mecp.Message? message) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final used = line == null ? 0 : utf8.encode(line).length;
    final fits = used <= widget.maxBytes;
    final canSend =
        line != null && message != null && fits && _referenceOk && !_locating;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (line != null)
              // All of it: scrolls rather than crowd out the form when the
              // text is large.
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 120),
                child: SingleChildScrollView(
                  child: Text(line, style: MeshTheme.mono(fontSize: 12)),
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    line == null
                        ? l10n.mecp_composeIncomplete
                        : l10n.mecp_composeBytes(used, widget.maxBytes),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: fits ? scheme.onSurfaceVariant : scheme.error,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                FilledButton.icon(
                  onPressed: canSend ? () => _send(line, message) : null,
                  icon: const Icon(Icons.send, size: 18),
                  label: Text(l10n.mecp_composeSend),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
