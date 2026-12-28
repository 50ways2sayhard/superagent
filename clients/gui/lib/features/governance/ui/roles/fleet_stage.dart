import 'package:material_ui/material_ui.dart';

import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import 'roles_section.dart';

/// 团队角色配置管理面板（v0.6 单节点控制面）
class FleetStage extends StatelessWidget {
  const FleetStage({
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
      scrollKey: const Key('shell.fleetStage'),
      controller: scrollController,
      children: [RolesSection(conn: conn, gov: gov)],
    );
  }
}
