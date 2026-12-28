import 'package:equatable/equatable.dart';

/// One live terminal session on the Hub host.
class TerminalSessionView extends Equatable {
  final String sessionId;
  final int pid;
  final String shell;
  final String cwd;
  final int cols;
  final int rows;
  final bool attached;
  final bool exited;
  final int? exitCode;

  const TerminalSessionView({
    required this.sessionId,
    this.pid = 0,
    this.shell = '',
    this.cwd = '',
    this.cols = 80,
    this.rows = 24,
    this.attached = false,
    this.exited = false,
    this.exitCode,
  });

  factory TerminalSessionView.fromJson(Map<String, dynamic> json) {
    return TerminalSessionView(
      sessionId: json['sessionId'] as String? ?? '',
      pid: (json['pid'] as num?)?.toInt() ?? 0,
      shell: json['shell'] as String? ?? '',
      cwd: json['cwd'] as String? ?? '',
      cols: (json['cols'] as num?)?.toInt() ?? 80,
      rows: (json['rows'] as num?)?.toInt() ?? 24,
      attached: json['attached'] as bool? ?? false,
      exited: json['exited'] as bool? ?? false,
      exitCode: (json['exitCode'] as num?)?.toInt(),
    );
  }

  @override
  List<Object?> get props => [
    sessionId,
    pid,
    shell,
    cwd,
    cols,
    rows,
    attached,
    exited,
    exitCode,
  ];
}
