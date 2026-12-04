import 'dart:async';

import 'package:flutter/material.dart';

import '../story_update/story_import.dart';
import '../story_update/story_section_kind.dart';
import '../story_update/story_updater.dart';
import '../theme/loremark_theme.dart';

/// [elapsed] as minutes and seconds, such as `2:51`.
String formatStoryElapsed(Duration elapsed) {
  final seconds = elapsed.isNegative ? 0 : elapsed.inSeconds;
  return '${seconds ~/ 60}:${'${seconds % 60}'.padLeft(2, '0')}';
}

/// What the reader is told when an update fails. Failing never changes the
/// Story Map, and most failures have been charged for, so it says both.
String describeStoryUpdateFailure(StoryUpdateOutcome outcome) {
  const nothingSaved = 'Nothing was saved.';
  const mayCharge =
      'Nothing was saved, but your provider may still charge for it.';
  // The model answers differently each time, so a bad answer can be asked for
  // again. Each try is charged, so it is the reader's call.
  const updateAgain = 'Update again for a new answer.';
  final message = outcome.message;
  switch (outcome.status) {
    case 'api_error':
      return switch (outcome.category) {
        'authentication' || 'permission_denied' =>
          'Your API key was rejected. Check it in Settings. $nothingSaved',
        'rate_limit' =>
          'Your provider is limiting requests, or your credit has run out. '
              'Try again later. $nothingSaved',
        'network' || 'timeout' => 'The request didn’t finish. $mayCharge',
        'server_error' =>
          'Your provider had a problem. Try again later. $nothingSaved',
        _ => 'Your provider refused the request: $message. $nothingSaved',
      };
    case 'refusal':
      return 'The model declined this section. $mayCharge';
    case 'incomplete':
      return 'The model’s answer was cut off. $mayCharge';
    case 'failed' || 'empty_output':
      return 'The model gave no usable answer. $mayCharge';
    case 'schema_invalid':
      return 'The model’s answer wasn’t in the expected form. $mayCharge '
          '$updateAgain';
    case 'validation_failed':
      final errors = outcome.issues.where((issue) => issue.isError).toList();
      final quotesOnly = errors.every(
        (issue) => issue.code == 'quote_not_found',
      );
      if (quotesOnly) {
        return 'The model’s answer had ${errors.length} quote(s) that aren’t '
            'in the book, and Strict quote check is on. $mayCharge '
            '$updateAgain';
      }
      final first = errors.first.message;
      final what = errors.length == 1
          ? 'failed 1 check: $first'
          : 'failed ${errors.length} checks. The first: $first';
      return 'The model’s answer $what. $mayCharge $updateAgain';
    case 'stale_base':
      return 'The Story Map changed during the update. Try again. $mayCharge';
    default:
      return '${message ?? 'The update failed.'} $nothingSaved';
  }
}

/// Compact controls shared by the timeline and the empty Story Map.
class StoryMapActions extends StatelessWidget {
  const StoryMapActions({
    super.key,
    required this.showUpdate,
    required this.onUpdate,
    required this.onLoad,
    required this.onExport,
    required this.filesEnabled,
  });

  final bool showUpdate;
  final VoidCallback? onUpdate;
  final VoidCallback onLoad;
  final VoidCallback onExport;
  final bool filesEnabled;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (showUpdate)
        FilledButton.tonal(
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 32),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            visualDensity: VisualDensity.compact,
            backgroundColor: LoremarkColors.panel,
            foregroundColor: LoremarkColors.olive,
            textStyle: Theme.of(context).textTheme.labelLarge,
          ),
          onPressed: onUpdate,
          child: const Text('Update'),
        ),
      PopupMenuButton<VoidCallback>(
        enabled: filesEnabled,
        tooltip: 'Story Map files',
        icon: const Icon(Icons.more_horiz),
        padding: EdgeInsets.zero,
        style: IconButton.styleFrom(minimumSize: const Size(40, 40)),
        onSelected: (action) => action(),
        itemBuilder: (context) => [
          PopupMenuItem(value: onLoad, child: const Text('Load from file…')),
          PopupMenuItem(value: onExport, child: const Text('Export files…')),
        ],
      ),
    ],
  );
}

/// What an update under way looks like: how long it has been running, large,
/// so it is plain that something is happening, and that the reader can go back
/// to the book meanwhile.
class StoryUpdatingCard extends StatelessWidget {
  const StoryUpdatingCard({
    super.key,
    required this.title,
    required this.onCancel,
    required this.startedAt,
    required this.step,
    required this.total,
    required this.runStartedAt,
    this.now = DateTime.now,
    required this.cancelling,
    required this.stopping,
    required this.onKeepReading,
  });

  final String title;
  final VoidCallback? onCancel;

  /// When the section being added began.
  final DateTime startedAt;

  /// Which of the [total] sections is being added, counted from 0.
  final int step;
  final int total;

  /// When the first of them began.
  final DateTime? runStartedAt;
  final DateTime Function() now;
  final bool cancelling;
  final bool stopping;
  final VoidCallback? onKeepReading;

  @override
  Widget build(BuildContext context) {
    const muted = TextStyle(
      fontSize: 12,
      height: 1.4,
      color: LoremarkColors.muted,
    );
    final buttonShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(9),
    );
    final theme = Theme.of(context);
    return _StoryActivityCard(
      color: LoremarkColors.card,
      border: LoremarkColors.line,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.end,
              spacing: 8,
              children: [
                StoryElapsedTime(
                  startedAt: startedAt,
                  now: now,
                  style: const TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w600,
                    height: 1.1,
                    color: LoremarkColors.ink,
                  ),
                ),
                const Text('elapsed', style: muted),
              ],
            ),
            if (total > 1)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Wrap(
                  children: [
                    Text('Section ${step + 1} of $total', style: muted),
                    if (runStartedAt case final runStartedAt?) ...[
                      const Text(' · ', style: muted),
                      StoryElapsedTime(
                        startedAt: runStartedAt,
                        now: now,
                        style: muted,
                      ),
                      const Text(' in all', style: muted),
                    ],
                  ],
                ),
              ),
            if (!cancelling) ...[
              const SizedBox(height: 4),
              Text(
                stopping
                    ? 'This section will still be added, since it’s been '
                          'sent. No more will be started.'
                    : total > 1
                    ? 'Each section can take a few minutes. You can keep '
                          'reading, and you’ll be told when they’re done. '
                          'Keep Loremark open.'
                    : 'This can take a few minutes. You can keep reading, '
                          'and you’ll be told when it’s done. Keep Loremark '
                          'open.',
                style: muted,
              ),
            ],
            const SizedBox(height: 8),
            OverflowBar(
              alignment: MainAxisAlignment.end,
              overflowAlignment: OverflowBarAlignment.end,
              spacing: 8,
              overflowSpacing: 4,
              children: [
                if (!cancelling && onKeepReading != null)
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      backgroundColor: LoremarkColors.panel,
                      foregroundColor: LoremarkColors.olive,
                      side: const BorderSide(color: LoremarkColors.chipBorder),
                      shape: buttonShape,
                      textStyle: theme.textTheme.labelLarge,
                    ),
                    onPressed: onKeepReading,
                    child: const Text('Keep reading'),
                  ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: theme.colorScheme.error,
                    foregroundColor: theme.colorScheme.onError,
                    shape: buttonShape,
                    textStyle: theme.textTheme.labelLarge,
                  ),
                  onPressed: cancelling ? null : onCancel,
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The result stays visible until it is dismissed or the next activity starts.
class StoryActivityMessage extends StatelessWidget {
  const StoryActivityMessage({
    super.key,
    this.notice,
    this.failure,
    this.onClose,
  });

  final String? notice;
  final String? failure;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return _StoryActivityCard(
      color: failure == null ? LoremarkColors.card : colors.errorContainer,
      border: failure == null
          ? LoremarkColors.line
          : colors.error.withValues(alpha: 0.25),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                14,
                12,
                onClose == null ? 14 : 0,
                12,
              ),
              child: Semantics(
                liveRegion: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (notice case final notice?)
                      Text(notice, style: theme.textTheme.bodySmall),
                    if (failure case final failure?)
                      Text(
                        failure,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onErrorContainer,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (onClose != null)
            IconButton(
              onPressed: onClose,
              tooltip: 'Dismiss result',
              icon: const Icon(Icons.close, size: 18),
            ),
        ],
      ),
    );
  }
}

class _StoryActivityCard extends StatelessWidget {
  const _StoryActivityCard({
    required this.color,
    required this.border,
    required this.child,
  });

  final Color color;
  final Color border;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
    child: Material(
      color: color,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: border),
      ),
      child: child,
    ),
  );
}

/// How long an update has been running, as `m:ss`, ticking once a second. It
/// is its own widget so that a tick rebuilds this text and nothing around it.
///
/// Plain text rather than a spinner: an endless animation would keep widget
/// tests from settling.
class StoryElapsedTime extends StatefulWidget {
  const StoryElapsedTime({
    super.key,
    required this.startedAt,
    this.now = DateTime.now,
    this.style,
  });

  final DateTime startedAt;

  /// The time now; tests replace it.
  final DateTime Function() now;
  final TextStyle? style;

  @override
  State<StoryElapsedTime> createState() => _StoryElapsedTimeState();
}

class _StoryElapsedTimeState extends State<StoryElapsedTime> {
  late final Timer _ticker;

  @override
  void initState() {
    super.initState();
    // Each tick reads the clock rather than counting, so the time stays right
    // if the system holds the app back for a moment.
    _ticker = Timer.periodic(
      const Duration(seconds: 1),
      (_) => setState(() {}),
    );
  }

  @override
  void dispose() {
    _ticker.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Text(
      formatStoryElapsed(widget.now().difference(widget.startedAt)),
      // Digits of one width, so what is beside them doesn't shift each second.
      style: (widget.style ?? const TextStyle()).copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}

/// Asks which sections to add, and says what adding them involves and what it
/// leaves out. For a new map, the first one picked is where it starts. Returns
/// those picked, in reading order, or null if the reader backs out.
///
/// Only the next section is picked to begin with, so adding several is always
/// the reader's choice.
Future<List<StorySectionChoice>?> showStorySectionsSheet(
  BuildContext context, {
  required StoryUpdateStatus status,
  required String providerLabel,
}) {
  final first = status.suggestedStart ?? status.nextSectionId;
  return showModalBottomSheet<List<StorySectionChoice>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) => _StorySectionsSheet(
      status: status,
      providerLabel: providerLabel,
      picked: {?first},
    ),
  );
}

class _StorySectionsSheet extends StatefulWidget {
  const _StorySectionsSheet({
    required this.status,
    required this.providerLabel,
    required this.picked,
  });

  final StoryUpdateStatus status;
  final String providerLabel;

  /// The sections picked to begin with.
  final Set<String> picked;

  @override
  State<_StorySectionsSheet> createState() => _StorySectionsSheetState();
}

class _StorySectionsSheetState extends State<_StorySectionsSheet> {
  late final Set<String> _picked = {...widget.picked};

  late final List<StorySectionChoice> _choices = [
    if (widget.status.next case final next?
        when !widget.status.choices.any(
          (choice) => choice.sectionId == next.sectionId,
        ))
      next,
    ...widget.status.choices,
  ];

  void _pickMainText() => setState(() {
    _picked
      ..clear()
      ..addAll([
        for (final choice in _choices)
          if (choice.canPick && choice.kind == StorySectionKind.story)
            choice.sectionId,
      ]);
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final isNew = widget.status.isNewStore;
    final picked = [
      for (final choice in _choices)
        if (_picked.contains(choice.sectionId)) choice,
    ];
    final lastPicked = picked.isEmpty ? -1 : _choices.indexOf(picked.last);
    final leftOut = [
      for (var i = 0; i < lastPicked; i++)
        if (!_picked.contains(_choices[i].sectionId)) _choices[i].title,
    ];
    final provider = widget.providerLabel;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(
              isNew ? 'Build a Story Map' : 'Add sections',
              style: theme.textTheme.titleMedium,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Wrap(
              children: [
                TextButton(
                  onPressed: _pickMainText,
                  child: const Text('Select all main text'),
                ),
                TextButton(
                  onPressed: _picked.isEmpty
                      ? null
                      : () => setState(_picked.clear),
                  child: const Text('Clear'),
                ),
              ],
            ),
          ),
          // The list gets most of the room, but what picking costs and leaves
          // out keeps some, scrolling if it must.
          Flexible(
            flex: 3,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final choice in _choices)
                  CheckboxListTile(
                    value: _picked.contains(choice.sectionId),
                    onChanged: choice.canPick
                        ? (value) => setState(() {
                            if (value ?? false) {
                              _picked.add(choice.sectionId);
                            } else {
                              _picked.remove(choice.sectionId);
                            }
                          })
                        : null,
                    controlAffinity: ListTileControlAffinity.leading,
                    dense: true,
                    title: Text(
                      choice.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: _subtitle(choice),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Each section is sent to $provider with the map so far, '
                    'as its own request, which $provider charges for. They run '
                    'one at a time, in reading order, and stop at the first '
                    'that doesn’t go through.',
                    style: muted,
                  ),
                  if (leftOut.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      _leftOutWarning(leftOut),
                      style: muted?.copyWith(color: theme.colorScheme.error),
                    ),
                  ],
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: OverflowBar(
              alignment: MainAxisAlignment.end,
              overflowAlignment: OverflowBarAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: picked.isEmpty
                      ? null
                      : () => Navigator.pop(context, picked),
                  child: Text(
                    picked.length == 1
                        ? 'Add 1 section'
                        : 'Add ${picked.length} sections',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// What [choice] is, beside its title: the next section, what part of the
  /// book it looks like, or why it can't be added.
  Widget? _subtitle(StorySectionChoice choice) {
    final notes = [
      if (choice.sectionId == widget.status.nextSectionId) 'Next',
      ?choice.kind.label,
      // The timeline explains why the next section is blocked.
      if (!choice.canPick) 'Can’t be read reliably',
    ];
    if (notes.isEmpty) return null;
    return Text(
      notes.join(' · '),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// How the reader wants to stop the sections being added.
enum StoryStopChoice {
  /// Let the section being added finish and go in, and start no more.
  afterThisOne,

  /// Drop the section being added, and start no more.
  now,
}

/// Asks before the update under way is cancelled, since Cancel is where Update
/// was, and pressing Update twice mustn't throw away a paid request. With
/// [remaining] sections still to start after [current], it can also stop once
/// [current] is done. Returns how to stop, or null to keep going.
Future<StoryStopChoice?> showStoryCancelDialog(
  BuildContext context, {
  String? current,
  int remaining = 0,
}) {
  final section = current ?? 'this section';
  final later = remaining == 1
      ? 'the 1 section after it isn’t started'
      : 'the $remaining sections after it aren’t started';
  return showDialog<StoryStopChoice>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(
        remaining == 0 ? 'Cancel this update?' : 'Stop adding sections?',
      ),
      content: SingleChildScrollView(
        child: Text(
          remaining == 0
              ? 'Nothing will be saved, but your provider may still charge for '
                    'the request.'
              : 'Stop after this one: $section is still added, and $later.\n\n'
                    'Cancel now: $section isn’t saved, but your provider may '
                    'still charge for it, and $later.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Keep going'),
        ),
        if (remaining > 0)
          // Olive, like Update: it stops, but the section being added is
          // still kept.
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, StoryStopChoice.afterThisOne),
            child: const Text('Stop after this one'),
          ),
        // Red, like Cancel in the bar: this throws away a paid request.
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
            foregroundColor: Theme.of(context).colorScheme.onError,
          ),
          onPressed: () => Navigator.pop(context, StoryStopChoice.now),
          child: Text(remaining == 0 ? 'Cancel update' : 'Cancel now'),
        ),
      ],
    ),
  );
}

/// Asks before [staged] takes the place of the map here, which has
/// [currentSections] sections, if it could be read. Returns whether to go ahead.
Future<bool> showStoryReplaceDialog(
  BuildContext context, {
  required int? currentSections,
  required StagedStoryImport staged,
}) async {
  String count(int sections) =>
      sections == 1 ? '1 section' : '$sections sections';
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Replace this Story Map?'),
      content: SingleChildScrollView(
        child: Text(
          [
            if (currentSections != null)
              'The map here has ${count(currentSections)}.',
            'The file has ${count(staged.sectionCount)}.',
            if (staged.viewOnly)
              'It can only be viewed, not updated, since it’s a single file.',
            'Replacing deletes the map here. Export first if you want to keep '
                'it.',
          ].join(' '),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Replace'),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

/// Says that the sections called [titles] can't be added once those after
/// them are. A long list is cut short, so the warning stays readable.
String _leftOutWarning(List<String> titles) {
  const shown = 5;
  final listed = titles.length <= shown + 1
      ? titles.join(', ')
      : '${titles.take(shown).join(', ')} and ${titles.length - shown} more';
  return titles.length == 1
      ? 'This skips 1 section: $listed. It can’t be added later.'
      : 'This skips ${titles.length} sections: $listed. They '
            'can’t be added later.';
}
