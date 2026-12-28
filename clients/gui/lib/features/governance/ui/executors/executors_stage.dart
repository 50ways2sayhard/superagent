import 'package:material_ui/material_ui.dart';

import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import 'executors_section.dart';

/// 本机执行器配置管理面板（workers.yaml profiles）
class ExecutorsStage extends StatelessWidget {
  const ExecutorsStage({
    super.key,
    required this.conn,
    required this.gov,
    required this.scrollController,
  });

  final HubConnectionState conn;
  final GovernanceState gov;
  final ScrollController scrollController;

  @override
  Widget build(BuildContext context) {
    return StageScrollBody(
      scrollKey: const Key('shell.executorsStage'),
      controller: scrollController,
      children: [ExecutorsSection(conn: conn, gov: gov)],
    );
  }
}
