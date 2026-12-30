import 'dart:async';
import 'dart:io';

bool get isExternalEditorSupported =>
    Platform.isMacOS || Platform.isLinux || Platform.isWindows;

const _knownGuiEditors = <String>{
  'code',
  'code-insiders',
  'cursor',
  'zed',
  'windsurf',
  'subl',
  'idea',
  'webstorm',
  'pycharm',
  'goland',
  'fleet',
};

Future<bool> _tryStart(String executable, List<String> arguments) async {
  try {
    await Process.start(executable, arguments, mode: ProcessStartMode.detached);
    return true;
  } catch (_) {
    return false;
  }
}

Future<bool> _tryRun(
  String executable,
  List<String> arguments, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  Process? process;
  try {
    process = await Process.start(executable, arguments);
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    final exitCode = await process.exitCode.timeout(timeout);
    return exitCode == 0;
  } catch (_) {
    process?.kill();
    return false;
  }
}

/// Builds `dbus-send` arguments for `org.freedesktop.FileManager1.ShowItems`,
/// percent-encoding commas so `dbus-send` does not split `array:string:` paths.
List<String> buildLinuxRevealDbusArgs(String target) {
  final uri = Uri.file(target).toString().replaceAll(',', '%2C');
  return [
    '--session',
    '--print-reply',
    '--dest=org.freedesktop.FileManager1',
    '--type=method_call',
    '/org/freedesktop/FileManager1',
    'org.freedesktop.FileManager1.ShowItems',
    'array:string:$uri',
    'string:',
  ];
}

Future<bool> openPathInExternalEditor(String path) async {
  final target = path.trim();
  if (target.isEmpty || !isExternalEditorSupported) return false;

  // 1. Respect configured GUI $VISUAL / $EDITOR if it is a known desktop IDE.
  final envEditor =
      (Platform.environment['VISUAL'] ?? Platform.environment['EDITOR'] ?? '')
          .trim();
  if (envEditor.isNotEmpty) {
    final parts = envEditor.split(RegExp(r'\s+'));
    final cmd = parts.first;
    final base = cmd.split(Platform.pathSeparator).last.toLowerCase();
    if (_knownGuiEditors.contains(base)) {
      final args = [...parts.skip(1), target];
      if (await _tryStart(cmd, args)) return true;
    }
  }

  // 2. Try common desktop IDE CLIs on PATH.
  for (final cli in const ['cursor', 'code', 'zed']) {
    if (await _tryStart(cli, [target])) return true;
  }

  // 3. Fall back to the OS default opener.
  if (Platform.isMacOS) {
    return _tryStart('open', [target]);
  }
  if (Platform.isLinux) {
    return _tryStart('xdg-open', [target]);
  }
  if (Platform.isWindows) {
    return _tryStart('explorer', [target]);
  }
  return false;
}

Future<bool> revealPathInFileManager(String path) async {
  final target = path.trim();
  if (target.isEmpty || !isExternalEditorSupported) return false;

  if (Platform.isMacOS) {
    return _tryStart('open', ['-R', target]);
  }
  if (Platform.isWindows) {
    return _tryStart('explorer', ['/select,$target']);
  }
  if (Platform.isLinux) {
    final dbusOk = await _tryRun('dbus-send', buildLinuxRevealDbusArgs(target));
    if (dbusOk) return true;
    final parent = File(target).parent.path;
    return _tryStart('xdg-open', [parent]);
  }
  return false;
}
