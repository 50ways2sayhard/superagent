import '../../core/protocol/superagent_client.dart';
import 'conversation_repository.dart';
import 'governance_repository.dart';
import 'insights_repository.dart';
import 'plan_repository.dart';
import 'preview_repository.dart';
import 'terminal_repository.dart';
import 'ticket_repository.dart';
import 'workspace_fs_repository.dart';

export 'conversation_repository.dart';
export 'governance_repository.dart';
export 'insights_repository.dart';
export 'plan_repository.dart';
export 'preview_repository.dart';
export 'terminal_repository.dart';
export 'ticket_repository.dart';
export 'workspace_fs_repository.dart';

/// Bundles all narrow domain repositories for a connected Hub session.
class HubRepositories {
  final TicketRepository tickets;
  final PlanRepository plans;
  final ConversationRepository conversation;
  final GovernanceRepository governance;
  final InsightsRepository insights;
  final WorkspaceFsRepository workspaceFs;
  final TerminalRepository terminal;
  final PreviewRepository preview;

  const HubRepositories({
    required this.tickets,
    required this.plans,
    required this.conversation,
    required this.governance,
    required this.insights,
    required this.workspaceFs,
    required this.terminal,
    this.preview = const UnsupportedPreviewRepository(),
  });

  factory HubRepositories.fromTransport(SuperAgentTransport transport) {
    return HubRepositories(
      tickets: TransportTicketRepository(transport),
      plans: TransportPlanRepository(transport),
      conversation: TransportConversationRepository(transport),
      governance: TransportGovernanceRepository(transport),
      insights: TransportInsightsRepository(transport),
      workspaceFs: TransportWorkspaceFsRepository(transport),
      terminal: TransportTerminalRepository(transport),
      preview: TransportPreviewRepository(transport),
    );
  }
}
