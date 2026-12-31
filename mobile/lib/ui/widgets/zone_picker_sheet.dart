import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:timezone/timezone.dart' as tz;

/// A searchable IANA time zone picker. Pops the chosen zone, or null when dismissed.
class ZonePickerSheet extends StatefulWidget {
  const ZonePickerSheet({super.key, required this.selected});

  final String selected;

  @override
  State<ZonePickerSheet> createState() => _ZonePickerSheetState();
}

class _ZonePickerSheetState extends State<ZonePickerSheet> {
  final _controller = TextEditingController();
  late final List<String> _zones;
  String _query = '';

  @override
  void initState() {
    super.initState();
    ensureTimeZonesInitialized();
    final names = tz.timeZoneDatabase.locations.keys.toSet()..add(defaultZone);
    _zones = names.toList()..sort();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _zones
        : [
            for (final z in _zones)
              if (z.toLowerCase().contains(q)) z,
          ];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.75,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: TextField(
                  key: const ValueKey('zone-search'),
                  controller: _controller,
                  decoration: InputDecoration(labelText: l.preferences_timezone_search),
                  onChanged: (value) => setState(() => _query = value),
                ),
              ),
              Expanded(
                child: filtered.isEmpty
                    ? Center(child: Text(l.preferences_timezone_none))
                    : ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (context, i) {
                          final zone = filtered[i];
                          return ListTile(
                            title: Text(zone, textDirection: TextDirection.ltr),
                            trailing: zone == widget.selected ? const Icon(LucideIcons.check, size: 20) : null,
                            onTap: () => Navigator.of(context).pop(zone),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
