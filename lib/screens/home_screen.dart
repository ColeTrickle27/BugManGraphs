import '../widgets/graph_page_chrome.dart';
import 'package:flutter/material.dart';

import '../models/job.dart';
import '../services/cloud_drafts/graph_draft_workspace.dart';
import 'cloud_drafts/account_graph_gallery.dart';
import '../services/graph_repository.dart';
import '../theme/app_theme.dart';
import '../widgets/ops_brain_home_button.dart';
import 'graph_canvas_screen.dart';
import 'new_job_screen.dart';
import '../services/cloud_graph_history.dart';
import '../services/cloud_graph_history_factory.dart';
import '../services/bugman_portal_service.dart';
import '../services/bugman_portal_service_factory.dart';
import '../services/portal_sign_in.dart';
import '../services/standalone_graph_transfer.dart';
import 'cloud_graph_history_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    this.jobs = const [],
    this.repository,
    this.cloudDraftWorkspace,
    this.cloudHistoryService,
    this.portalService,
    this.openStandaloneGraph,
    super.key,
  });

  final List<Job> jobs;
  final GraphRepository? repository;
  final GraphDraftWorkspace? cloudDraftWorkspace;
  final CloudGraphHistoryService? cloudHistoryService;
  final BugManPortalService? portalService;
  final OpenStandaloneGraph? openStandaloneGraph;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final CloudGraphHistoryService? _cloudHistory =
      widget.cloudHistoryService ?? createCloudGraphHistoryService();
  late final BugManPortalService _portal =
      widget.portalService ?? createBugManPortalService();
  late final OpenStandaloneGraph? _standalone = widget.openStandaloneGraph ??
      createStandaloneGraphOpener(widget.repository, _portal);
  bool _openingStandalone = false;

  @override
  void dispose() {
    if (widget.cloudHistoryService == null) _cloudHistory?.close();
    super.dispose();
  }
  late Future<List<SavedGraphSummary>> _savedGraphs = _loadGraphs();

  Future<List<SavedGraphSummary>> _loadGraphs() async {
    final repository = widget.repository;
    final saved = repository == null
        ? <SavedGraphSummary>[]
        : await repository.listGraphs();
    final savedIds = saved.map((item) => item.id).toSet();
    return [
      ...saved,
      for (final job in widget.jobs)
        if (!savedIds.contains(job.id))
          SavedGraphSummary(
            id: job.id,
            job: job,
            updatedAt: job.createdDate,
            isPersisted: false,
          ),
    ];
  }

  void _refresh() {
    setState(() {
      _savedGraphs = _loadGraphs();
    });
  }

  @override
  Widget build(BuildContext context) {
    if(widget.cloudDraftWorkspace!=null)return AccountGraphGallery(workspace:widget.cloudDraftWorkspace!,legacyRepository:widget.repository);
    return Scaffold(
      backgroundColor: const Color(0xFFF1F0F2),
      appBar: AppBar(
        title: const Text('BugManGraphs'),
        actions: [
          if (_cloudHistory?.isAvailable == true && _portal.isAvailable)
            IconButton(tooltip: 'Cloud graph history', icon: const Icon(Icons.cloud_outlined),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => CloudGraphHistoryScreen(service: _cloudHistory!, portal: _portal)))),
          const OpsBrainHomeButton(),
        ],
        centerTitle: false,
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(4),
          child: SizedBox(
            height: 4,
            child: ColoredBox(color: AppColors.red),
          ),
        ),
      ),
      body: GraphPageBackdrop(
          child: SafeArea(
              child: Column(children: [
        const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: GraphPageHero(
                title: 'Your Graphs',
                subtitle:
                    'Create, measure and document your next inspection.')),
        Expanded(
            child: FutureBuilder<List<SavedGraphSummary>>(
          future: _savedGraphs,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return widget.jobs.isEmpty
                  ? const _EmptyJobsState()
                  : const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return Center(
                child: TextButton.icon(
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Saved graphs could not be loaded'),
                ),
              );
            }
            final graphs = snapshot.data ?? const <SavedGraphSummary>[];
            if (graphs.isEmpty) return const _EmptyJobsState();
            return ListView.separated(
              padding: EdgeInsets.fromLTRB(
                  16, 16, 16, _standalone == null ? 16 : 88),
              itemCount: graphs.length,
              separatorBuilder: (context, index) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final graph = graphs[index];
                return _JobCard(
                  job: graph.job,
                  onTap: () => _openGraph(graph),
                  onEdit: graph.isPersisted ? () => _editGraph(graph) : null,
                  onDelete:
                      graph.isPersisted ? () => _deleteGraph(graph) : null,
                  onOpenStandalone: graph.isPersisted && _standalone != null
                      ? () => _openStandalone(graph)
                      : null,
                );
              },
            );
          },
        )),
      ]))),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.red,
        onPressed: () async {
          await Navigator.of(context).pushNamed(NewJobScreen.routeName);
          if (mounted) _refresh();
        },
        icon: const Icon(Icons.add),
        label: const Text('New Job'),
        shape: const StadiumBorder(
          side: BorderSide(color: AppColors.white, width: 2),
        ),
      ),
    );
  }

  Future<void> _openStandalone(SavedGraphSummary graph) async {
    if (_openingStandalone) return;
    _openingStandalone = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text('Opening standalone Graphs…'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(),
            SizedBox(height: 16),
            Text('Checking the editable copy in Customer Files. '
                'Your original stays on this device.'),
          ]),
        ),
      ),
    );
    Object? failure;
    try {
      await _standalone!(graph);
    } catch (error) {
      failure = error;
    } finally {
      _openingStandalone = false;
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }
    if (!mounted || failure == null) return;
    final issue = failure is StandaloneGraphIssue
        ? failure
        : StandaloneGraphIssue.unconfirmed;
    final signIn =
        failure is PortalAuthenticationException ? failure.signInUrl : null;
    final message = signIn == null
        ? issue.message
        : 'Sign in to Ops Brain in a new tab, then return here and try again.';
    final retry = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Couldn’t open standalone Graphs'),
        content:
            Text('$message\n\nYour original drawing is still on this device.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close')),
          if (signIn != null)
            FilledButton(
              onPressed: () {
                openPortalSignIn(signIn);
                Navigator.pop(context);
              },
              child: const Text('Sign in in new tab'),
            )
          else if (issue == StandaloneGraphIssue.unconfirmed)
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Try again')),
        ],
      ),
    );
    if (mounted && retry == true) await _openStandalone(graph);
  }

  Future<void> _openGraph(SavedGraphSummary summary) async {
    final repository = widget.repository;
    if (repository == null || !summary.isPersisted) {
      await Navigator.of(context).pushNamed(
        GraphCanvasScreen.routeName,
        arguments: summary.job,
      );
    } else {
      final document = await repository.loadGraph(summary.id);
      if (!mounted) return;
      if (document == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Saved graph could not be opened')),
        );
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (context) => GraphCanvasScreen(
            document: document,
            fitToContentOnOpen: true,
            repository: repository,
          ),
        ),
      );
    }
    if (mounted) _refresh();
  }

  Future<void> _editGraph(SavedGraphSummary summary) async {
    final repository = widget.repository;
    if (repository == null || !summary.isPersisted) return;
    final existing = await repository.loadGraph(summary.id);
    if (existing?.requiresStationWorkspace == true) {
      existing!.dispose();
      if (mounted) await _openGraph(summary);
      return;
    }
    existing?.dispose();
    if (!mounted) return;
    Job? editedJob;
    editedJob = await Navigator.of(context).push<Job>(
      MaterialPageRoute<Job>(
        builder: (context) => NewJobScreen(
          initialJob: summary.job,
          editOnly: true,
          onCreateJob: (job) => editedJob = job,
        ),
      ),
    );
    if (!mounted || editedJob == null) return;
    final document = await repository.loadGraph(summary.id);
    if (document == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Saved graph could not be updated')),
        );
      }
      return;
    }
    document.updateJob(editedJob!);
    await repository.saveGraph(document);
    document.markClean();
    if (mounted) _refresh();
  }

  Future<void> _deleteGraph(SavedGraphSummary summary) async {
    final repository = widget.repository;
    if (repository == null || !summary.isPersisted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete saved job?'),
        content: Text(
          '${summary.job.displayName} and its saved graph will be removed from this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await repository.deleteGraph(summary.id);
    if (!mounted) return;
    _refresh();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Saved job deleted')),
    );
  }
}

class _EmptyJobsState extends StatelessWidget {
  const _EmptyJobsState();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 600;
        final horizontalPadding = isCompact ? 16.0 : 32.0;
        final logoExtent = isCompact ? 120.0 : 150.0;

        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            24,
            horizontalPadding,
            104,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight:
                  (constraints.maxHeight - 128).clamp(0, double.infinity),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 620),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: AppColors.white,
                    border: Border.all(
                      color: const Color(0xFF7D7D7D),
                      width: 1.5,
                    ),
                    borderRadius: BorderRadius.circular(24),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x3D000000),
                        blurRadius: 24,
                        offset: Offset(0, 12),
                      ),
                    ],
                  ),
                  child: Padding(
                    padding: EdgeInsets.all(isCompact ? 24 : 40),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Image.asset(
                          AppAssets.hollomanLogo,
                          key: const ValueKey('holloman-logo'),
                          width: logoExtent,
                          height: logoExtent,
                          fit: BoxFit.contain,
                          semanticLabel: 'Holloman Exterminators logo',
                        ),
                        const SizedBox(height: 24),
                        Text(
                          'No jobs yet',
                          style: Theme.of(context)
                              .textTheme
                              .headlineSmall
                              ?.copyWith(
                                color: AppColors.black,
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Create a job to start a new structure graph.',
                          textAlign: TextAlign.center,
                          style:
                              Theme.of(context).textTheme.bodyLarge?.copyWith(
                                    color: AppColors.wolfGrey,
                                  ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _JobCard extends StatelessWidget {
  const _JobCard({
    required this.job,
    required this.onTap,
    this.onEdit,
    this.onDelete,
    this.onOpenStandalone,
  });

  final Job job;
  final VoidCallback onTap;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final VoidCallback? onOpenStandalone;

  @override
  Widget build(BuildContext context) {
    final address = job.serviceAddress.trim();
    final chips = <Widget>[
      if (job.pestPacLocationNumber.trim().isNotEmpty)
        _JobChip(
          icon: Icons.location_searching,
          label: 'Location # ${job.pestPacLocationNumber}',
        ),
      if (job.pestPacBillToNumber.trim().isNotEmpty)
        _JobChip(
          icon: Icons.receipt_long_outlined,
          label: 'Bill-To # ${job.pestPacBillToNumber}',
        ),
      if (job.serviceType.trim().isNotEmpty)
        _JobChip(
          icon: Icons.bug_report_outlined,
          label: job.serviceType,
        ),
    ];

    return Card(
      clipBehavior: Clip.antiAlias,
      color: AppColors.white,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: Color(0xFF7D7D7D), width: 1.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      job.displayName,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  if (onEdit != null || onDelete != null)
                    PopupMenuButton<_JobAction>(
                      key: const ValueKey('job-actions-menu'),
                      tooltip: 'Job actions',
                      icon: const Icon(
                        Icons.more_vert,
                        color: AppColors.black,
                      ),
                      onSelected: (action) {
                        switch (action) {
                          case _JobAction.edit:
                            onEdit?.call();
                          case _JobAction.delete:
                            onDelete?.call();
                        }
                      },
                      itemBuilder: (context) => [
                        if (onEdit != null)
                          const PopupMenuItem(
                            value: _JobAction.edit,
                            child: ListTile(
                              leading: Icon(Icons.edit_outlined),
                              title: Text('Edit job information'),
                            ),
                          ),
                        if (onDelete != null)
                          const PopupMenuItem(
                            value: _JobAction.delete,
                            child: ListTile(
                              leading: Icon(Icons.delete_outline),
                              title: Text('Delete saved job'),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
              if (address.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(address),
              ],
              if (chips.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: chips,
                ),
              ],
              if (onOpenStandalone != null) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: onOpenStandalone,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(64, 48),
                    visualDensity: VisualDensity.standard,
                  ),
                  icon: const Icon(Icons.open_in_browser),
                  label: const Text('Open in standalone Graphs'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

enum _JobAction { edit, delete }

class _JobChip extends StatelessWidget {
  const _JobChip({
    required this.icon,
    required this.label,
  });

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Chip(
      avatar: Icon(icon, size: 18),
      label: Text(label),
      visualDensity: VisualDensity.compact,
    );
  }
}
