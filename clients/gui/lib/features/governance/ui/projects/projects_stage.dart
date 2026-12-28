import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import 'projects_section.dart';

class ProjectsStage extends StatelessWidget {
  const ProjectsStage({
    super.key,
    required this.conn,
    required this.gov,
    required this.scrollController,
    required this.onStartChat,
  });

  final HubConnectionState conn;
  final GovernanceState gov;
  final ScrollController scrollController;
  final ValueChanged<ProjectView> onStartChat;

  @override
  Widget build(BuildContext context) {
    return StageScrollBody(
      scrollKey: const Key('shell.projectsStage'),
      controller: scrollController,
      children: [
        ProjectsSection(
          conn: conn,
          gov: gov,
          onStartChatWithProject: onStartChat,
        ),
      ],
    );
  }
}
