import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

bool _timezoneDatabaseInitialized = false;

/// Initializes the bundled standard slim IANA timezone database idempotently.
///
/// Called eagerly during app startup in `main.dart` and lazily by helpers so
/// unit/widget tests never observe an uninitialized database.
void ensureTimezoneDatabaseInitialized() {
  if (_timezoneDatabaseInitialized &&
      tz.timeZoneDatabase.locations.isNotEmpty) {
    return;
  }
  tzdata.initializeTimeZones();
  _timezoneDatabaseInitialized = true;
}

/// Returns `true` when [timezone] matches a known IANA timezone identifier in
/// the bundled database (including `UTC`).
///
/// Note: Unlike the Hub (`src/config/cron.ts`), which validates via
/// `Intl.DateTimeFormat` (accepting case-insensitive names, `GMT`, `Etc/GMT+8`,
/// and legacy link aliases), this client helper intentionally performs an
/// exact-case lookup against the bundled slim `latest.dart` database so the
/// picker and local preview engine only evaluate canonical IANA identifiers.
/// If a Hub config already holds a non-canonical alias, the GUI flags it inline
/// and prompts the user to select the canonical IANA identifier.
bool isValidIanaTimezone(String timezone) =>
    resolveIanaLocation(timezone) != null;

/// Validates an optional IANA timezone string.
///
/// Empty/null values are valid (meaning local device timezone). Returns a
/// localized Chinese error message when [timezone] is not a valid canonical
/// IANA zone in the bundled database.
String? validateIanaTimezone(String? timezone) {
  final trimmed = timezone?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  if (isValidIanaTimezone(trimmed)) return null;
  return '无效的 IANA 时区：$trimmed（请从内置时区库选择，如 Asia/Shanghai、America/New_York 或 UTC）';
}

/// Resolves [timezone] to a [tz.Location], or `null` when empty or unknown.
tz.Location? resolveIanaLocation(String? timezone) {
  final trimmed = timezone?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  ensureTimezoneDatabaseInitialized();
  if (trimmed == 'UTC') return tz.UTC;
  return tz.timeZoneDatabase.locations[trimmed];
}

/// Formats a UTC offset duration as `UTC+8`, `UTC-5`, `UTC+5:30`, or `UTC+0`.
String formatUtcOffset(Duration offset) {
  final totalMinutes = offset.inMinutes;
  final sign = totalMinutes < 0 ? '-' : '+';
  final absMinutes = totalMinutes.abs();
  final hours = absMinutes ~/ 60;
  final minutes = absMinutes % 60;
  if (minutes == 0) {
    return 'UTC$sign$hours';
  }
  return 'UTC$sign$hours:${minutes.toString().padLeft(2, '0')}';
}

/// Represents a selectable IANA timezone option with its current UTC offset.
class IanaTimezoneOption {
  final String id;
  final String offsetLabel;
  final int offsetMinutes;

  const IanaTimezoneOption({
    required this.id,
    required this.offsetLabel,
    required this.offsetMinutes,
  });

  String get displayLabel => '$id ($offsetLabel)';

  bool matchesQuery(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    return id.toLowerCase().contains(q) ||
        offsetLabel.toLowerCase().contains(q) ||
        displayLabel.toLowerCase().contains(q);
  }
}

/// Returns a sorted list of all bundled IANA timezones with current UTC offsets.
List<IanaTimezoneOption> listIanaTimezoneOptions({DateTime? referenceTime}) {
  ensureTimezoneDatabaseInitialized();
  final refMs = (referenceTime ?? DateTime.now()).millisecondsSinceEpoch;
  final ids = <String>{'UTC', ...tz.timeZoneDatabase.locations.keys}.toList()
    ..sort();
  return [
    for (final id in ids)
      () {
        final loc = resolveIanaLocation(id)!;
        final zoned = tz.TZDateTime.fromMillisecondsSinceEpoch(loc, refMs);
        final offset = zoned.timeZoneOffset;
        return IanaTimezoneOption(
          id: id,
          offsetLabel: formatUtcOffset(offset),
          offsetMinutes: offset.inMinutes,
        );
      }(),
  ];
}

/// Returns the formatted UTC offset (e.g. `UTC-5`) for [timezone] at
/// [referenceTime], or `null` if [timezone] is empty or not in the bundled
/// IANA database.
String? formatIanaTimezoneOffset(String? timezone, {DateTime? referenceTime}) {
  final loc = resolveIanaLocation(timezone);
  if (loc == null) return null;
  final refMs = (referenceTime ?? DateTime.now()).millisecondsSinceEpoch;
  final zoned = tz.TZDateTime.fromMillisecondsSinceEpoch(loc, refMs);
  return formatUtcOffset(zoned.timeZoneOffset);
}

/// Formats an IANA timezone ID with its current UTC offset, e.g.
/// `America/New_York (UTC-5)`.
String formatIanaTimezoneLabel(String timezone, {DateTime? referenceTime}) {
  final trimmed = timezone.trim();
  final offset = formatIanaTimezoneOffset(
    trimmed,
    referenceTime: referenceTime,
  );
  if (offset == null) return trimmed;
  return '$trimmed ($offset)';
}

/// Formats a compact label describing the local device timezone at [reference].
String formatLocalTimezoneLabel(DateTime reference) {
  final local = reference.toLocal();
  final offset = formatUtcOffset(local.timeZoneOffset);
  final name = local.timeZoneName.trim();
  if (name.isEmpty || name == offset) {
    return offset;
  }
  return '$name, $offset';
}

/// Formats a preview trigger instant in either [location] (job timezone) or
/// local device time (`location == null`), including weekday, timezone
/// abbreviation, and UTC offset.
String formatZonedPreviewDateTime(DateTime instant, {tz.Location? location}) {
  String two(int v) => v.toString().padLeft(2, '0');
  const weekNames = ['日', '一', '二', '三', '四', '五', '六'];
  final DateTime dt;
  final String abbr;
  if (location != null) {
    final zoned = tz.TZDateTime.fromMillisecondsSinceEpoch(
      location,
      instant.millisecondsSinceEpoch,
    );
    dt = zoned;
    abbr = zoned.timeZone.abbreviation.trim();
  } else {
    dt = instant.toLocal();
    abbr = dt.timeZoneName.trim();
  }
  final wd = weekNames[dt.weekday % 7];
  final offset = formatUtcOffset(dt.timeZoneOffset);
  final suffix = abbr.isNotEmpty && abbr != offset
      ? ' $abbr ($offset)'
      : ' ($offset)';
  return '${dt.year}-${two(dt.month)}-${two(dt.day)} (周$wd) ${two(dt.hour)}:${two(dt.minute)}$suffix';
}
